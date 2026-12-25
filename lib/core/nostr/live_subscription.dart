import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import 'ingress_limits.dart';
import 'nostr_event.dart';
import 'relay_url_policy.dart';
import 'safe_json.dart';

/// Delay before reconnecting after [attempt] failures: 2s, 4s, 8s ... max 60s.
Duration reconnectDelay(int attempt) {
  final seconds = min(60, 1 << min(attempt, 6));
  return Duration(seconds: seconds);
}

// Keep the canonical validation unchanged, but never execute its expensive
// work in a live socket callback on the UI isolate.
NostrEvent? _verifyLiveEvent(Map<String, dynamic> json) =>
    NostrEvent.fromJsonVerified(json);

int _unixNow() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Gift wraps (kind 1059) for [pubkey]. NIP-59 backdates wrap timestamps by
/// up to two days, so the window must reach back further than "now".
Map<String, dynamic> giftWrapLiveFilter(String pubkey) => {
      'kinds': [1059],
      '#p': [pubkey.toLowerCase()],
      'since': _unixNow() - 3 * 24 * 60 * 60,
      'limit': 100,
    };

/// Interactions aimed at [pubkey]: replies, reposts, reactions, zaps, votes,
/// and follows. These are not backdated.
Map<String, dynamic> notificationLiveFilter(String pubkey) => {
      'kinds': [1, 3, 6, 7, 1018],
      '#p': [pubkey.toLowerCase()],
      'since': _unixNow() - 300,
      'limit': 100,
    };

/// Keeps one WebSocket per relay open with a single REQ, reconnects with
/// backoff, tears down and re-establishes sockets whenever [TorProxyService]
/// routing policy changes, and reports each unique verified event once.
class LiveSubscription {
  LiveSubscription({
    required this.relays,
    required this.filter,
    required this.onEvent,
    this.onStatus,
  });

  final List<String> relays;
  final Map<String, dynamic> filter;

  /// Called once per unique verified event, with the relay that delivered it.
  final void Function(NostrEvent event, String relay) onEvent;

  /// Optional status for debugging, such as "connected".
  final void Function(String relay, String status)? onStatus;

  final String _subId = 'molstr-live-${DateTime.now().microsecondsSinceEpoch}';
  final Map<String, RoutedWebSocket> _routedChannels = {};
  final Map<String, StreamSubscription<dynamic>> _subs = {};
  final Map<String, Timer> _retryTimers = {};
  final Map<String, int> _failures = {};
  final Set<String> _seenIds = {};
  TorProxyService? _observedTorService;
  VoidCallback? _routingListener;
  bool _running = false;
  Future<void>? _verificationTail;

  bool get isRunning => _running;

  @visibleForTesting
  bool get hasPendingVerification => _verificationTail != null;

  void start() {
    if (_running) return;
    _running = true;
    _attachRoutingListener();
    for (final relay in relays.toSet()) {
      _connect(relay);
    }
  }

  void _attachRoutingListener() {
    final service = TorProxyService.activeInstalledService;
    if (service == null) return;
    _observedTorService = service;
    _routingListener = _handleRoutingChanged;
    service.addRoutingListener(_routingListener!);
  }

  void _detachRoutingListener() {
    final service = _observedTorService;
    final listener = _routingListener;
    _observedTorService = null;
    _routingListener = null;
    if (service != null && listener != null) {
      service.removeRoutingListener(listener);
    }
  }

  void _handleRoutingChanged() {
    if (!_running) return;
    _abortAllSocketsAndTimers();
    _failures.clear();
    // Re-bind in case a new TorProxyService instance was installed.
    _detachRoutingListener();
    _attachRoutingListener();
    for (final relay in relays.toSet()) {
      _connect(relay);
    }
  }

  void _connect(String relay) {
    if (!_running) return;
    final targetUrl = tryNormalizeConnectableRelayUrl(
      relay,
      torEnabled: TorProxyService.isTorRoutingActive,
    );
    if (targetUrl == null) {
      // Do not spin reconnect timers on unsafe relays or .onion relays while
      // Tor is disabled; _handleRoutingChanged will connect .onion relays if
      // Tor is later enabled.
      onStatus?.call(relay, 'blocked by routing policy');
      return;
    }

    final torService = TorProxyService.activeInstalledService;
    final connectGen = torService?.routingGeneration;

    try {
      final routed = TorProxyService.connectInstalledCancellableWebSocket(
        Uri.parse(targetUrl),
      );
      _routedChannels[relay] = routed;
      // asyncMap pauses this relay's delivery while its frame is processed.
      // Together with the shared tail below, there is at most one verification
      // worker per LiveSubscription and one admitted frame per relay stream.
      _subs[relay] = routed.channel.stream
          .asyncMap(
              (raw) => _handle(relay, routed, torService, connectGen, raw))
          .listen(
        (_) {},
        onError: (_) {
          if (_routedChannels[relay] == routed) _scheduleReconnect(relay);
        },
        onDone: () {
          if (_routedChannels[relay] == routed) _scheduleReconnect(relay);
        },
      );
      routed.channel.ready.then((_) {
        if (!_running || _routedChannels[relay] != routed) {
          routed.abort();
          return;
        }
        if (torService != null && torService.routingGeneration != connectGen) {
          routed.abort();
          return;
        }
        _failures[relay] = 0;
        onStatus?.call(relay, 'connected');
        routed.channel.sink.add(jsonEncode(['REQ', _subId, filter]));
      }).catchError((_) {
        if (_routedChannels[relay] == routed) _scheduleReconnect(relay);
      });
    } catch (_) {
      _scheduleReconnect(relay);
    }
  }

  bool _owns(String relay, RoutedWebSocket routed) =>
      _running && identical(_routedChannels[relay], routed);

  Future<void> _handle(String relay, RoutedWebSocket routed,
      TorProxyService? routing, int? generation, dynamic raw) async {
    bool current() =>
        _owns(relay, routed) &&
        identical(routing, TorProxyService.activeInstalledService) &&
        routing?.routingGeneration == generation;

    if (raw is! String || !current() || !IngressLimits.acceptMessage(raw)) {
      return;
    }
    try {
      final message = safeJsonDecode(raw);
      if (message is! List || message.length < 2) return;
      if (message[1] != _subId) return;

      if (message[0] == 'EVENT' && message.length >= 3) {
        final json = message[2];
        if (json is! Map<String, dynamic> || !IngressLimits.acceptEvent(json)) {
          return;
        }
        final id = json['id'];
        if (id is! String || _seenIds.contains(id)) return;

        final previous = _verificationTail;
        final finished = Completer<void>();
        _verificationTail = finished.future;
        try {
          if (previous != null) await previous;
          // A close/restart/routing change can retire a queued socket while
          // another relay is being verified. Never start its obsolete work.
          if (!current() || _seenIds.contains(id)) return;
          final event = await compute(_verifyLiveEvent, json,
              debugLabel: 'molstr-live-event-verification');
          // Workers cannot be recalled. Admission is checked again before
          // publishing any verified result to UI/unread observers.
          if (event == null || !current() || _seenIds.contains(event.id)) {
            return;
          }
          // Invalid deliveries never enter the deduplication set; an authentic
          // event with the same claimed ID can still arrive from another relay.
          _seenIds.add(event.id);
          if (_seenIds.length > 5000) _seenIds.remove(_seenIds.first);
          onEvent(event, relay);
        } finally {
          if (identical(_verificationTail, finished.future)) {
            _verificationTail = null;
          }
          finished.complete(); // Failure/retirement must not poison the queue.
        }
      } else if (message[0] == 'CLOSED') {
        onStatus?.call(relay, 'closed by relay');
      }
    } catch (_) {
      // Ignore malformed messages from untrusted relays.
    }
  }

  void _scheduleReconnect(String relay) {
    if (!_running) return;
    if (_retryTimers[relay]?.isActive ?? false) return;

    unawaited(_subs.remove(relay)?.cancel());
    _routedChannels.remove(relay)?.abort();

    final failures = (_failures[relay] ?? 0) + 1;
    _failures[relay] = failures;
    final delay = reconnectDelay(failures);
    onStatus?.call(relay, 'reconnecting in ${delay.inSeconds}s');

    _retryTimers[relay] = Timer(delay, () {
      _retryTimers.remove(relay);
      _connect(relay);
    });
  }

  void _abortAllSocketsAndTimers() {
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    for (final sub in _subs.values) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    for (final routed in _routedChannels.values) {
      try {
        routed.channel.sink.add(jsonEncode(['CLOSE', _subId]));
      } catch (_) {}
      routed.abort();
    }
    _routedChannels.clear();
  }

  void close() {
    _running = false;
    _detachRoutingListener();
    _abortAllSocketsAndTimers();
    _failures.clear();
  }
}
