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
    _lookup = _ReceiptLookup(
        lookupOverride ?? ZapProviderHttpsLookup(routing: routing));
    _resolver = ZapProviderResolver(
      lookup: _lookup,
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
  bool get _liveContext {
    try {
      return routing.isInstalled &&
          (!routing.config.enabled || routing.isSupported) &&
          (isContextCurrent?.call() ?? true);
    } catch (_) {
      return false;
    }
  }

  // A failed observation permanently retires this consent/evidence revision.
  // Restoring a callback or HTTP override is not a fresh verification action.
  bool _scopeRevoked = false;
  bool get _contextCurrent {
    if (!_liveContext) _revokeScope();
    return !_scopeRevoked;
  }

  // No notification here: evidence reads can occur while a widget is building.
  void _revokeScope() {
    if (_scopeRevoked) return;
    _scopeRevoked = true;
    _revision++;
    _adapter.cancel();
    _workflow.cancel();
    _lookup.cancel();
    _result = null;
    // Keep an existing expiry tick long enough to notify display listeners.
    // A getter may run during build, so it cannot notify them synchronously.
    _age.stop();
  }

  late final _ReceiptLookup _lookup;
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
      if (_result != null) _revokeScope();
      return null;
    }
    final result = _result?.currentAggregate();
    if (_result != null && result == null) _revokeScope();
    return result;
  }

  void cancelCurrent() {
    _revokeScope();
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
    if (!_liveContext) {
      cancelCurrent();
      return;
    }
    if (_globalBusy) {
      _message = 'Another receipt check is still settling. Try again shortly.';
      notifyListeners();
      return;
    }
    _globalBusy = true;
    // Only this explicit, newly admitted action renews the consent revision.
    _scopeRevoked = false;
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
      void release() {
        _globalBusy = false;
        _busy = false;
        if (!_disposed) notifyListeners();
      }

      if (_lookup.hasPending) {
        // Resolver timeout/cancellation is a logical result, not proof that a
        // provider socket settled. Disposing/reopening cannot create capacity.
        if (!_disposed) notifyListeners();
        unawaited(_lookup.settled.then((_) => release()));
      } else {
        release();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    routing.removeRoutingListener(_routeChanged);
    _adapter.cancel();
    _workflow.cancel();
    _lookup.cancel();
    _expiry?.cancel();
    _result = null;
    _age.stop();
    super.dispose();
  }
}

/// Track actual provider completion separately from resolver logical deadlines.
/// Private to the receipt-display boundary; payment/resolver behavior is not
/// changed. No further requests are scheduled after the workflow has returned.
class _ReceiptLookup implements ZapProviderLookup {
  _ReceiptLookup(this._delegate);
  final ZapProviderLookup _delegate;
  final _pending = <_ReceiptOperation>{};
  bool get hasPending => _pending.isNotEmpty;
  Future<void> get settled => Future.wait(_pending.map((op) => op.settled));

  @override
  ZapProviderLookupOperation start(Uri url) {
    final operation = _ReceiptOperation(_delegate.start(url));
    _pending.add(operation);
    unawaited(operation.settled.then((_) {
      _pending.remove(operation);
    }));
    return operation;
  }

  void cancel() {
    for (final operation in _pending.toList()) {
      operation.cancel();
    }
  }
}

class _ReceiptOperation implements ZapProviderLookupOperation {
  _ReceiptOperation(this._delegate) {
    try {
      result = _delegate.result;
    } catch (_) {
      // An operation started but exposed no trustworthy completion future.
      // Fail closed: cancellation cannot prove it settled or free capacity.
      result = Completer<ZapProviderLookupResponse>().future;
    }
    settled = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
  }
  final ZapProviderLookupOperation _delegate;
  @override
  late final Future<ZapProviderLookupResponse> result;
  late final Future<void> settled;
  bool _cancelled = false;
  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    try {
      _delegate.cancel();
    } catch (_) {/* Still not settled. */}
  }
}
