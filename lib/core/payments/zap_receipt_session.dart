import 'dart:async';

import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import '../nostr/nostr_event.dart';
import '../nostr/relay_url_policy.dart';
import 'zap_invoice_preflight.dart';
import 'zap_provider_https.dart';
import 'zap_provider_resolver.dart';
import 'zap_relay_adapter.dart';
import 'zap_verification_workflow.dart';

/// User-initiated, single-note observed receipt verification. No background
/// provider lookups, notification authority, payment authority or persisted
/// totals. Whole snapshots replace previous ones; subtotals are never merged.
class ZapReceiptSession extends ChangeNotifier {
  ZapReceiptSession({
    required this.target,
    required this.routing,
    this.isContextCurrent,
    @visibleForTesting ZapRelayAdapter? adapterOverride,
    @visibleForTesting ZapProviderLookup? lookupOverride,
  }) {
    _adapter = adapterOverride ?? ZapRelayAdapter(routing);
    _resolver = ZapProviderResolver(
      lookup: lookupOverride ?? ZapProviderHttpsLookup(routing: routing),
      routingGeneration: () => routing.routingGeneration,
    );
    _workflow = ZapVerificationWorkflow(
      resolver: _resolver,
      routingGeneration: () => routing.routingGeneration,
      isCurrentProfile: (author, id) =>
          !_disposed &&
          _contextCurrent &&
          author == target.pubkey &&
          _profile?.id == id &&
          !_blocked.contains(author),
      parallelism: 1,
    );
    routing.addRoutingListener(_routeChanged);
  }

  final NostrEvent target;
  final TorProxyService routing;

  /// Captured UI consent scope: account, relay list and foreground lifetime.
  /// Checked before network work, after awaits and every aggregate read.
  final bool Function()? isContextCurrent;
  bool get _contextCurrent {
    try {
      return isContextCurrent?.call() ?? true;
    } catch (_) {
      return false;
    }
  }

  late final ZapRelayAdapter _adapter;
  late final ZapProviderResolver _resolver;
  late final ZapVerificationWorkflow _workflow;
  NostrEvent? _profile;
  final Set<String> _blocked = {};
  ZapWorkflowResult? _result;
  Timer? _expiry;
  DateTime? _observedAt;
  final Stopwatch _age = Stopwatch();
  bool _disposed = false;
  bool _busy = false;
  int _revision = 0;
  String? _message;

  // Shared capacity remains held until network/worker operations actually
  // settle, even if the sheet/card is dismissed during cancellation.
  static bool _globalBusy = false;

  bool get busy => _busy;
  String? get message => _message;
  DateTime? get observedAt => aggregate == null ? null : _observedAt;
  ZapObservedAggregate? get aggregate {
    if (_disposed ||
        !_contextCurrent ||
        !_age.isRunning ||
        _age.elapsed >= const Duration(minutes: 2)) {
      return null;
    }
    return _result?.currentAggregate();
  }

  void cancelCurrent() {
    _revision++;
    _adapter.cancel();
    _workflow.cancel();
    _result = null;
    _expiry?.cancel();
    _age.stop();
    if (!_disposed) {
      _message =
          'Receipt check cancelled or routing changed. Previous evidence was invalidated.';
      notifyListeners();
    }
  }

  void _routeChanged() => cancelCurrent();

  /// Call only after the user has read the provider-lookup privacy notice and
  /// pressed the explicit verification action. Never call from init/build.
  Future<void> verify(List<String> configuredRelays) async {
    if (_disposed || _busy) return;
    if (!_contextCurrent) {
      cancelCurrent();
      return;
    }
    if (_globalBusy) {
      _message = 'Another receipt check is still settling. Try again shortly.';
      notifyListeners();
      return;
    }
    _globalBusy = true;
    final revision = ++_revision;
    _busy = true;
    _result = null;
    _message = null;
    _expiry?.cancel();
    _workflow.cancel();
    notifyListeners();
    try {
      if (!routing.isInstalled ||
          (routing.config.enabled && !routing.isSupported) ||
          target.kind != 1 ||
          !target.verify() ||
          configuredRelays.isEmpty ||
          configuredRelays.length > 8) {
        throw const FormatException();
      }
      final relays = <Uri>{};
      for (final raw in configuredRelays) {
        final normalized = tryNormalizeConnectableRelayUrl(raw,
            torEnabled: routing.config.enabled);
        if (normalized == null) throw const FormatException();
        relays.add(Uri.parse(normalized));
      }
      final generation = routing.routingGeneration;
      final snapshot = await _adapter.collect(
        configuredRelays: relays,
        authors: {target.pubkey},
        targetIds: {target.id},
        previousProfiles: [if (_profile != null) _profile!],
        previouslyBlocked: _blocked,
        timeout: Duration(seconds: routing.config.enabled ? 15 : 8),
      );
      if (_disposed ||
          !_contextCurrent ||
          revision != _revision ||
          generation != routing.routingGeneration) {
        return;
      }
      if (snapshot == null || !snapshot.profiles.inputWithinLimits) {
        throw const FormatException();
      }
      _blocked.addAll(snapshot.profiles.blockedAuthors);
      _profile = snapshot.profiles.profiles[target.pubkey];
      if (_blocked.contains(target.pubkey) ||
          _profile == null ||
          snapshot.receipts.isEmpty) {
        _message =
            'No verifiable receipt snapshot available. This is not a zero-zap assertion.';
        return;
      }
      final result = await _workflow.inspect(
        inputs: snapshot.receipts.map((receipt) => ZapVerificationInput(
              receipt: receipt,
              target: target,
              profile: _profile!,
            )),
        network: ZapInvoiceNetwork.bitcoin,
      );
      if (_disposed ||
          !_contextCurrent ||
          revision != _revision ||
          generation != routing.routingGeneration) {
        return;
      }
      _result = result;
      _observedAt = DateTime.now();
      _age
        ..reset()
        ..start();
      if (aggregate == null) {
        _message = 'Receipts could not be authenticated. No subtotal is shown.';
      } else {
        _message =
            'Observed provider assertions only — not settlement proof or a global total.';
        _expiry = Timer.periodic(const Duration(seconds: 1), (_) {
          if (aggregate == null) {
            _result = null;
            _expiry?.cancel();
            if (!_disposed) notifyListeners();
          }
        });
      }
    } catch (_) {
      if (!_disposed && revision == _revision && _contextCurrent) {
        _message =
            'Receipt check unavailable or incomplete. No subtotal is shown.';
      }
    } finally {
      _globalBusy = false;
      if (!_disposed) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    routing.removeRoutingListener(_routeChanged);
    _adapter.cancel();
    _workflow.cancel();
    _expiry?.cancel();
    _result = null;
    _age.stop();
    super.dispose();
  }
}
