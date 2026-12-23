import 'package:path_provider/path_provider.dart';

import '../network/tor_proxy_service.dart';
import '../nostr/identity_service.dart';
import '../nostr/relay_service.dart';
import 'nwc_store.dart';
import 'zap_nwc_journal_continuity.dart';
import 'zap_outgoing_payment_coordinator.dart';

/// One process-wide coordinator: closing/reopening UI cannot free an active
/// attempt, reset profile observations, or bypass the global concurrency bound.
class GuardedNwcRuntime {
  GuardedNwcRuntime._(this.continuity, this.coordinator);
  final ZapNwcJournalContinuity continuity;
  final OutgoingZapPaymentCoordinator coordinator;
  static Future<GuardedNwcRuntime>? _instance;
  static IdentityService? _identity;
  static TorProxyService? _routing;
  static RelayService? _relays;

  static Future<GuardedNwcRuntime> obtain({
    required IdentityService identityService,
    required TorProxyService routing,
    required RelayService relayService,
  }) {
    if (_instance != null) {
      if (!identical(_identity, identityService) ||
          !identical(_routing, routing) ||
          !identical(_relays, relayService)) {
        throw StateError('NWC runtime context replaced. Restart required.');
      }
      return _instance!;
    }
    _identity = identityService;
    _routing = routing;
    _relays = relayService;
    return _instance = _create(identityService, routing, relayService);
  }

  static Future<GuardedNwcRuntime> _create(IdentityService identity,
      TorProxyService routing, RelayService relays) async {
    // Never preferences, downloads, cache, or a caller-chosen external path.
    final root = await getApplicationSupportDirectory();
    final continuity = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: root.path,
      continuityStorage: SecureZapJournalContinuityStorage(),
    );
    return GuardedNwcRuntime._(
        continuity,
        OutgoingZapPaymentCoordinator(
          identityService: identity,
          nwcStore: NwcStore(),
          torProxyService: routing,
          journalContinuity: continuity,
          relayService: relays,
        ));
  }
}
