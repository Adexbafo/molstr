import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../network/tor_proxy_service.dart';
import '../nostr/ingress_limits.dart';
import '../nostr/nostr_event.dart';
import '../nostr/safe_json.dart';
import 'zap_relay_collection.dart';

/// Experimental explicitly invoked adapter; no production caller exists. Relays
/// must come from trusted user configuration, never from receipt data. EOSE
/// does not prove completeness. Full privacy and Tor review is still required.
class ZapRelayAdapter {
  ZapRelayAdapter(TorProxyService routing)
      : _connect = ((uri) {
          final connection = routing.connectCancellableWebSocket(uri);
          return _RelayConnection(connection.channel, connection.abort);
        }),
        _generation = (() => routing.routingGeneration),
        _addListener = routing.addRoutingListener,
        _removeListener = routing.removeRoutingListener,
        _allowed = (() =>
            routing.isInstalled &&
            (!routing.config.enabled || routing.isSupported));

  @visibleForTesting
  ZapRelayAdapter.forTesting({
    required WebSocketChannel Function(Uri) connect,
    required int Function() generation,
    required void Function(VoidCallback) addListener,
    required void Function(VoidCallback) removeListener,
  })  : _connect = ((uri) {
          final channel = connect(uri);
          return _RelayConnection(channel, () {
            unawaited(channel.sink.close().catchError((_) {}));
          });
        }),
        _generation = generation,
        _addListener = addListener,
        _removeListener = removeListener,
        _allowed = (() => true);

  final _RelayConnection Function(Uri) _connect;
  final int Function() _generation;
  final void Function(VoidCallback) _addListener;
  final void Function(VoidCallback) _removeListener;
  final bool Function() _allowed;
  bool _busy = false;
  void Function()? _cancel;

  /// Aborts the current snapshot, including while profile verification runs.
  void cancel() => _cancel?.call();

  Future<ZapRelaySnapshot?> collect({
    required Set<Uri> configuredRelays,
    required Set<String> authors,
    required Set<String> targetIds,
    Iterable<NostrEvent> previousProfiles = const [],
    Set<String> previouslyBlocked = const {},
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (_busy) return null;
    _busy = true;
    final channels = <_RelayConnection>[];
    final subscriptions = <StreamSubscription<dynamic>>[];
    Timer? timer;
    VoidCallback? listener;
    var canceled = false;
    final done = Completer<bool>();
    ZapRelayCollection? collector;
    void abort() {
      canceled = true;
      collector?.fail();
      if (!done.isCompleted) done.complete(false);
      for (final channel in channels) {
        try {
          channel.abort();
        } catch (_) {}
      }
    }

    _cancel = abort;
    try {
      if (!_allowed() ||
          timeout <= Duration.zero ||
          timeout > const Duration(seconds: 15) ||
          configuredRelays.isEmpty ||
          configuredRelays.length > 8 ||
          configuredRelays.any((u) => !_validRelay(u))) {
        return null;
      }
      final relays = configuredRelays.toList(growable: false);
      final generation = _generation();
      collector = ZapRelayCollection(
          relayIds: relays.map((r) => r.toString()).toSet(),
          authors: authors,
          targetIds: targetIds,
          routingGeneration: _generation);
      // Snapshot caller-owned sets/lists before the first async boundary.
      final authorSet = Set<String>.of(authors);
      final targetSet = Set<String>.of(targetIds);
      final blocked = Set<String>.of(previouslyBlocked);
      final prior = <NostrEvent>[];
      var priorCharacters = 0;
      for (final event in previousProfiles.take(513)) {
        if (prior.length >= 512) return null;
        final snapshot = _copyPrior(event);
        priorCharacters += snapshot.$2;
        if (priorCharacters > 1000000) return null;
        prior.add(snapshot.$1);
      }
      final relayEose = <String>{};
      final profileCounts = <String, int>{};
      final receiptCounts = <String, int>{};
      var frames = 0;
      final id = 'zap${Random.secure().nextInt(1 << 32).toRadixString(16)}';
      listener = abort;
      _addListener(listener);
      if (_generation() != generation || !_allowed()) return null;
      timer = Timer(timeout, abort);
      for (final relay in relays) {
        if (canceled) break;
        final name = relay.toString();
        final connection = _connect(relay);
        channels.add(connection);
        final channel = connection.channel;
        subscriptions.add(channel.stream.listen(
            (raw) {
              if (canceled || done.isCompleted) return;
              try {
                if (++frames > ZapRelayCollection.maxMessages ||
                    raw is! String ||
                    !IngressLimits.acceptMessage(raw)) {
                  abort();
                  return;
                }
                final message = safeJsonDecode(raw,
                    maxLength: IngressLimits.maxMessageLength);
                if (message is! List ||
                    message.length < 2 ||
                    message[1] != id) {
                  abort();
                  return;
                }
                if (message[0] == 'EOSE' && message.length == 2) {
                  collector!.endOfStoredEvents(name);
                  if (!relayEose.add(name)) {
                    abort();
                    return;
                  }
                  if (relayEose.length == relays.length && !done.isCompleted) {
                    done.complete(true);
                  }
                  return;
                }
                if (message[0] != 'EVENT' ||
                    message.length != 3 ||
                    relayEose.contains(name)) {
                  abort();
                  return;
                }
                final event = _parseEvent(message[2]);
                if (event == null) {
                  abort();
                  return;
                }
                if (event.kind == 0) {
                  if (!authorSet.contains(event.pubkey) ||
                      (profileCounts[name] = (profileCounts[name] ?? 0) + 1) >=
                          500) {
                    abort();
                    return;
                  }
                } else if (event.kind == 9735) {
                  if (!event.tags.any((tag) =>
                          tag.length >= 2 &&
                          tag[0] == 'e' &&
                          targetSet.contains(tag[1])) ||
                      (receiptCounts[name] = (receiptCounts[name] ?? 0) + 1) >=
                          65) {
                    abort();
                    return;
                  }
                } else {
                  abort();
                  return;
                }
                collector!.add(name, event);
              } catch (_) {
                abort();
              }
            },
            onError: (Object _) => abort(),
            onDone: () {
              if (!relayEose.contains(name)) abort();
            }));
        unawaited(channel.ready.then((_) {
          if (canceled ||
              done.isCompleted ||
              generation != _generation() ||
              !_allowed()) {
            abort();
            return;
          }
          channel.sink.add(jsonEncode([
            'REQ',
            id,
            {
              'kinds': [0],
              'authors': authorSet.toList(),
              'limit': 500
            },
            {
              'kinds': [9735],
              '#e': targetSet.toList(),
              'limit': 65
            },
          ]));
        }, onError: (Object _) => abort()).catchError((_) {
          abort();
        }));
      }
      if (!await done.future ||
          canceled ||
          generation != _generation() ||
          !_allowed()) {
        return null;
      }
      final result = await collector.finish(
          previousProfiles: prior, previouslyBlocked: blocked);
      if (canceled || generation != _generation() || !_allowed()) return null;
      return result;
    } catch (_) {
      return null;
    } finally {
      timer?.cancel();
      if (listener != null) _removeListener(listener);
      for (final sub in subscriptions) {
        unawaited(sub.cancel());
      }
      for (final channel in channels) {
        try {
          channel.abort();
        } catch (_) {}
      }
      _cancel = null;
      _busy = false;
    }
  }
}

class _RelayConnection {
  _RelayConnection(this.channel, this.abort);
  final WebSocketChannel channel;
  final void Function() abort;
}

bool _validRelay(Uri uri) =>
    uri.toString().length <= 256 &&
    (uri.scheme == 'wss' || uri.scheme == 'ws') &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment;

(NostrEvent, int) _copyPrior(NostrEvent e) {
  if (e.id.length != 64 ||
      e.pubkey.length != 64 ||
      e.sig.length != 128 ||
      e.content.length > 16384 ||
      e.tags.length > 128) {
    throw const FormatException();
  }
  var characters = e.content.length + 256;
  var tagCharacters = 0;
  final tags = <List<String>>[];
  for (final tag in e.tags) {
    if (tag.length > 16) throw const FormatException();
    for (final value in tag) {
      tagCharacters += value.length;
      if (value.length > 2048 || tagCharacters > 32768) {
        throw const FormatException();
      }
    }
    tags.add(List<String>.of(tag));
  }
  characters += tagCharacters;
  return (
    NostrEvent(
        id: e.id,
        pubkey: e.pubkey,
        createdAt: e.createdAt,
        kind: e.kind,
        tags: tags,
        content: e.content,
        sig: e.sig),
    characters
  );
}

NostrEvent? _parseEvent(Object? data) {
  if (data is! Map<String, dynamic> || !IngressLimits.acceptEvent(data)) {
    return null;
  }
  final id = data['id'], pubkey = data['pubkey'], sig = data['sig'];
  final kind = data['kind'],
      created = data['created_at'],
      content = data['content'],
      rawTags = data['tags'];
  if (id is! String ||
      pubkey is! String ||
      sig is! String ||
      kind is! int ||
      created is! int ||
      content is! String ||
      rawTags is! List ||
      rawTags.length > 128 ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(id) ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(pubkey) ||
      !RegExp(r'^[0-9a-f]{128}$').hasMatch(sig)) {
    return null;
  }
  final tags = <List<String>>[];
  var size = 0;
  for (final tag in rawTags) {
    if (tag is! List || tag.length > 16) return null;
    final items = <String>[];
    for (final v in tag) {
      if (v is! String) return null;
      size += v.length;
      if (size > 32768) return null;
      items.add(v);
    }
    tags.add(items);
  }
  return NostrEvent(
      id: id,
      pubkey: pubkey,
      sig: sig,
      createdAt: created,
      kind: kind,
      content: content,
      tags: tags);
}
