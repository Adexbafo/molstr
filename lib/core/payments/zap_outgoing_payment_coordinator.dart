import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

import '../network/tor_proxy_service.dart';
import '../nostr/identity_service.dart';
import '../nostr/nostr_event.dart';
import '../nostr/relay_service.dart';
import 'nwc.dart';
import 'nwc_cipher.dart';
import 'nwc_store.dart';
import 'zap_invoice_preflight.dart';
import 'zap_nwc_attempt_journal.dart';
import 'zap_nwc_journal_continuity.dart';
import 'zap_nwc_response_inspection.dart';
import 'zap_observed_profiles.dart';
import 'zap_outgoing_invoice_acquisition.dart';
import 'zap_outgoing_request_inspection.dart';
import 'zap_provider_https.dart';
import 'zap_provider_resolver.dart';
import 'zap_relay_adapter.dart';
import 'zap_service.dart';
import 'zap_sqlite_library.dart';

final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');
final RegExp _controlOrWhitespace = RegExp(r'[\x00-\x20\x7f]');
const int _maxZapMsats = 2100000000000000000;
const int _maxCommentUtf8Bytes = 1024;
const int _maxConfiguredRelays = 8;
const int _maxRetainedProfiles = 64;
const int _maxBlockedAuthors = 256;

/// Terminal classification for one isolated outgoing NWC zap attempt.
///
/// Guarded production coordinator contract: this type never retries automatically, and never proves on-chain or channel
/// settlement.
enum OutgoingZapPaymentStatus {
  /// The supplied single-use [OutgoingZapAction] was already consumed or
  /// belonged to another coordinator instance. Nothing was started.
  alreadyUsed,

  /// Stopped cleanly before entering [ZapNwcAttemptJournal.reserve] (or after
  /// [ZapNwcAttemptJournal.reserve] cleanly returned a non-committing status
  /// such as busy/full/invalid before any wallet relay socket was opened).
  /// Neither a journal reservation nor a wallet publication was performed by
  /// this invocation.
  stoppedBeforeReservation,

  /// [ZapNwcAttemptJournal.reserve] reported that `bitcoin:<paymentHash>` (or
  /// the signed request ID) was already recorded in `attempts_v3.sqlite`. This
  /// invocation did NOT open a wallet relay socket or publish. Check wallet
  /// history; never retry automatically.
  duplicateBlocked,

  /// Either [ZapNwcAttemptJournal.reserve] committed (or was in flight when an
  /// interruption/cancellation occurred, or its acknowledgement was unavailable),
  /// OR `sendNwcRequest` attempted publication without returning a verified
  /// matching preimage before timeout,
  /// cancellation, disconnect, early-response abort, or context invalidation.
  /// A payment or reservation MAY exist. Any recorded reservation remains
  /// permanent. Check wallet history; NEVER retry automatically.
  unknownOutcome,

  /// Publication was attempted and an authenticated response from the expected
  /// wallet for the exact `requestId` returned `pay_invoice` with a 32-byte
  /// preimage hashing (SHA-256) to the inspected invoice's `paymentHash`.
  /// Wallet-reported observation only — not independent settlement proof or
  /// authorization for another payment.
  matchingPreimageObserved,
}

/// Sanitized reason for [OutgoingZapPaymentStatus.stoppedBeforeReservation].
/// Contains no relay URLs, Lightning addresses, invoices, or exception text.
enum OutgoingZapStopReason {
  coordinatorBusy,
  cancelled,
  invalidInput,
  nativeRuntimeUnavailable,
  routingUnavailable,
  signerUnavailableOrChanged,
  walletUnavailableOrChanged,
  journalUninitialized,
  journalContinuityBroken,
  journalBusy,
  journalFull,
  journalUnavailable,
  profileUnavailableOrChanged,
  requestSigningOrInspectionFailed,
  invoiceAcquisitionFailed,
}

/// Sanitized outcome for one outgoing NWC zap attempt.
class OutgoingZapPaymentOutcome {
  const OutgoingZapPaymentOutcome._({
    required this.status,
    this.stopReason,
    required this.reservationCommitted,
    required this.publicationAttempted,
  });

  const OutgoingZapPaymentOutcome.alreadyUsed()
      : this._(
          status: OutgoingZapPaymentStatus.alreadyUsed,
          reservationCommitted: false,
          publicationAttempted: false,
        );

  const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
    OutgoingZapStopReason reason,
  ) : this._(
          status: OutgoingZapPaymentStatus.stoppedBeforeReservation,
          stopReason: reason,
          reservationCommitted: false,
          publicationAttempted: false,
        );

  const OutgoingZapPaymentOutcome.duplicateBlocked()
      : this._(
          status: OutgoingZapPaymentStatus.duplicateBlocked,
          reservationCommitted: false,
          publicationAttempted: false,
        );

  const OutgoingZapPaymentOutcome.unknownOutcome({
    required bool reservationCommitted,
    required bool publicationAttempted,
  }) : this._(
          status: OutgoingZapPaymentStatus.unknownOutcome,
          reservationCommitted: reservationCommitted,
          publicationAttempted: publicationAttempted,
        );

  const OutgoingZapPaymentOutcome.matchingPreimageObserved()
      : this._(
          status: OutgoingZapPaymentStatus.matchingPreimageObserved,
          reservationCommitted: true,
          publicationAttempted: true,
        );

  final OutgoingZapPaymentStatus status;

  /// Non-null only when [status] is
  /// [OutgoingZapPaymentStatus.stoppedBeforeReservation].
  final OutgoingZapStopReason? stopReason;

  /// True only when commitment was positively acknowledged. False on an
  /// unknown outcome does NOT prove that the worker did not commit.
  final bool reservationCommitted;
  final bool publicationAttempted;

  /// True when an earlier or current attempt may have paid or reserved this
  /// invoice (including an unavailable reservation acknowledgement), forbidding
  /// automatic retry.
  bool get requiresWalletHistoryCheck =>
      status == OutgoingZapPaymentStatus.unknownOutcome ||
      status == OutgoingZapPaymentStatus.duplicateBlocked;
}

/// Read-only reconciliation lookup result combining journal continuity status
/// with the underlying `attempts_v3.sqlite` record lookup when ready.
class OutgoingZapRecordedAttemptCheck {
  const OutgoingZapRecordedAttemptCheck._({
    required this.continuityStatus,
    this.lookup,
  });

  final ZapNwcJournalContinuityStatus continuityStatus;

  /// Non-null only when [continuityStatus] is
  /// [ZapNwcJournalContinuityStatus.ready].
  final ZapNwcJournalLookup? lookup;
}

/// Single-use cooperative cancellation token issued by one
/// [OutgoingZapPaymentCoordinator].
///
/// Cancelling before journal reservation prevents reservation and publication.
/// Cancelling during or after reservation or publication stops waiting and
/// aborts sockets, but cannot undo a committed reservation or published event.
class OutgoingZapAction {
  OutgoingZapAction._(this._coordinator);

  final OutgoingZapPaymentCoordinator _coordinator;
  final ZapOutgoingAcquisitionControl _acquisitionControl =
      ZapOutgoingAcquisitionControl();
  final NwcPublicationControl _publicationControl = NwcPublicationControl();
  final Completer<void> _cancelled = Completer<void>();
  final List<void Function()> _cancelHooks = [];
  bool _used = false;

  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
    }
    final hooks = List<void Function()>.of(_cancelHooks);
    _cancelHooks.clear();
    for (final hook in hooks) {
      try {
        hook();
      } catch (_) {}
    }
    _acquisitionControl.cancel();
    _publicationControl.cancel();
  }

  void _registerCancelHook(void Function() hook) {
    if (isCancelled) {
      try {
        hook();
      } catch (_) {}
      return;
    }
    _cancelHooks.add(hook);
  }
}

/// Single-use input describing one user-confirmed kind-1 note zap attempt.
class OutgoingZapPaymentRequest {
  OutgoingZapPaymentRequest({
    required this.target,
    required this.configuredRelays,
    required this.amountMsats,
    this.expectedRecipientProfile,
    this.expectedSenderPubkey,
    this.comment = '',
    this.overallTimeout = const Duration(seconds: 30),
    this.relayProfileTimeout = const Duration(seconds: 5),
    this.callbackTimeout = const Duration(seconds: 8),
    this.walletResponseTimeout = const Duration(seconds: 15),
  });

  final NostrEvent target;
  final List<String> configuredRelays;
  final int amountMsats;

  /// Optional signed kind-0 snapshot that the user confirmed against. When
  /// supplied, multi-relay collection must confirm this exact event remains the
  /// newest verified profile for `target.pubkey` (preventing both relay
  /// rollback to an older profile and silent mid-confirmation `lud16`
  /// rotation).
  final NostrEvent? expectedRecipientProfile;

  /// Optional expected 64-hex sender pubkey. When supplied, the active identity
  /// in [IdentityService] must match it throughout the attempt.
  final String? expectedSenderPubkey;

  final String comment;
  final Duration overallTimeout;
  final Duration relayProfileTimeout;
  final Duration callbackTimeout;
  final Duration walletResponseTimeout;

  bool _claimed = false;
}

class _VerifiedWalletSnapshot {
  const _VerifiedWalletSnapshot({
    required this.connection,
    required this.canonicalRelays,
    required this.encryption,
    required this.relayRoute,
  });

  final NwcConnection connection;
  final List<String> canonicalRelays;
  final NwcEncryption encryption;
  final NwcRelayRoute relayRoute;

  bool matchesSameWalletAndConfig(_VerifiedWalletSnapshot other) {
    if (connection.walletPubkey.toLowerCase() !=
            other.connection.walletPubkey.toLowerCase() ||
        connection.secret.toLowerCase() !=
            other.connection.secret.toLowerCase() ||
        encryption != other.encryption ||
        canonicalRelays.length != other.canonicalRelays.length) {
      return false;
    }
    for (var i = 0; i < canonicalRelays.length; i++) {
      if (canonicalRelays[i] != other.canonicalRelays[i]) {
        return false;
      }
    }
    return true;
  }
}

/// Guarded production coordinator for outgoing kind-1 NWC zap payments.
///
/// Joins native runtime preflight checks (`probeBolt11NativeRuntime` and
/// `probeZapSqliteRuntime`), canonical v3 journal continuity
/// ([ZapNwcJournalContinuity.openExisting] — never auto-provisioning),
/// multi-relay latest recipient profile verification ([ZapRelayAdapter] +
/// [selectObservedZapProfiles]), active signer and NWC wallet continuity across
/// external signing (`Amber` / `NIP-46` bunker), pinned provider discovery and
/// invoice callback ([ZapProviderHttpsLookup] + [acquireOutgoingZapInvoice]),
/// single-attempt `attempts_v3.sqlite` reservation, and production
/// [NwcRelayRoute] `pay_invoice` execution without automatic retry.
///
/// Wired only through the explicit connected-wallet review sheet. Native
/// runtime failures, unprovisioned/broken journals and context changes fail
/// closed. Physical-device acceptance is still required before distribution.
class OutgoingZapPaymentCoordinator {
  OutgoingZapPaymentCoordinator({
    required IdentityService identityService,
    required NwcStore nwcStore,
    required TorProxyService torProxyService,
    required ZapNwcJournalContinuity journalContinuity,
    RelayService? relayService,
    int maxIssuedActions = 64,
    int maxConcurrentAttempts = 1,
  }) : this._internal(
          identityService: identityService,
          nwcStore: nwcStore,
          journalContinuity: journalContinuity,
          relayService: relayService ?? RelayService(),
          maxIssuedActions: maxIssuedActions,
          maxConcurrentAttempts: maxConcurrentAttempts,
          isRoutingValid: () =>
              torProxyService.isInstalled &&
              (!torProxyService.config.enabled || torProxyService.isSupported),
          readRoutingGeneration: () => torProxyService.routingGeneration,
          addRoutingListener: torProxyService.addRoutingListener,
          removeRoutingListener: torProxyService.removeRoutingListener,
          isApprovedConfiguredRelay: (raw) => _isValidProductionRelayUrl(
            raw,
            torEnabled: torProxyService.config.enabled,
          ),
          isApprovedWalletRelay: (raw) => _isValidProductionRelayUrl(
            raw,
            torEnabled: torProxyService.config.enabled,
          ),
          relayAdapterFactory: () => ZapRelayAdapter(torProxyService),
          relayRouteFactory: () => NwcRelayRoute(torProxyService),
          providerHttpsLookup: ZapProviderHttpsLookup(routing: torProxyService),
          bolt11Probe: probeBolt11NativeRuntime,
          sqliteProbe: probeZapSqliteRuntime,
          clock: DateTime.now,
          monotonicClock: _defaultMonotonicClock(),
        );

  @visibleForTesting
  OutgoingZapPaymentCoordinator.forTesting({
    required IdentityService identityService,
    required NwcStore nwcStore,
    required ZapNwcJournalContinuity journalContinuity,
    required bool Function() isRoutingValid,
    required int Function() readRoutingGeneration,
    required void Function(VoidCallback) addRoutingListener,
    required void Function(VoidCallback) removeRoutingListener,
    required ZapRelayAdapter Function() relayAdapterFactory,
    required NwcRelayRoute Function() relayRouteFactory,
    required ZapProviderLookup providerLookup,
    required ZapInvoiceCallbackLookup callbackLookup,
    bool Function()? isTorEnabled,
    bool Function(String)? isApprovedConfiguredRelay,
    bool Function(String)? isApprovedWalletRelay,
    Bolt11NativeRuntimeStatus Function()? bolt11Probe,
    ZapSqliteRuntimeStatus Function()? sqliteProbe,
    DateTime Function()? clock,
    Duration Function()? monotonicClock,
    Duration providerSuccessTtl = const Duration(minutes: 10),
    Duration providerFailureTtl = const Duration(seconds: 30),
    Duration providerTimeout = const Duration(seconds: 8),
    Future<void> Function()? beforeJournalReserveForTesting,
    Future<void> Function()? afterJournalReserveForTesting,
    RelayService? relayService,
    int maxIssuedActions = 64,
    int maxConcurrentAttempts = 1,
  }) : this._withCustomTransport(
          identityService: identityService,
          nwcStore: nwcStore,
          journalContinuity: journalContinuity,
          relayService: relayService ?? RelayService(),
          maxIssuedActions: maxIssuedActions,
          maxConcurrentAttempts: maxConcurrentAttempts,
          isRoutingValid: isRoutingValid,
          readRoutingGeneration: readRoutingGeneration,
          addRoutingListener: addRoutingListener,
          removeRoutingListener: removeRoutingListener,
          isApprovedConfiguredRelay: isApprovedConfiguredRelay ??
              ((raw) => _isValidLoopbackOrProductionRelayUrl(
                    raw,
                    torEnabled: isTorEnabled?.call() ?? false,
                  )),
          isApprovedWalletRelay: isApprovedWalletRelay ??
              ((raw) => _isValidLoopbackOrProductionRelayUrl(
                    raw,
                    torEnabled: isTorEnabled?.call() ?? false,
                  )),
          relayAdapterFactory: relayAdapterFactory,
          relayRouteFactory: relayRouteFactory,
          providerLookup: providerLookup,
          callbackLookup: callbackLookup,
          bolt11Probe: bolt11Probe ?? probeBolt11NativeRuntime,
          sqliteProbe: sqliteProbe ?? probeZapSqliteRuntime,
          clock: clock ?? DateTime.now,
          monotonicClock: monotonicClock ?? _defaultMonotonicClock(),
          providerSuccessTtl: providerSuccessTtl,
          providerFailureTtl: providerFailureTtl,
          providerTimeout: providerTimeout,
          beforeJournalReserveForTesting: beforeJournalReserveForTesting,
          afterJournalReserveForTesting: afterJournalReserveForTesting,
        );

  OutgoingZapPaymentCoordinator._internal({
    required IdentityService identityService,
    required NwcStore nwcStore,
    required ZapNwcJournalContinuity journalContinuity,
    required RelayService relayService,
    required int maxIssuedActions,
    required int maxConcurrentAttempts,
    required bool Function() isRoutingValid,
    required int Function() readRoutingGeneration,
    required void Function(VoidCallback) addRoutingListener,
    required void Function(VoidCallback) removeRoutingListener,
    required bool Function(String) isApprovedConfiguredRelay,
    required bool Function(String) isApprovedWalletRelay,
    required ZapRelayAdapter Function() relayAdapterFactory,
    required NwcRelayRoute Function() relayRouteFactory,
    required ZapProviderHttpsLookup providerHttpsLookup,
    required Bolt11NativeRuntimeStatus Function() bolt11Probe,
    required ZapSqliteRuntimeStatus Function() sqliteProbe,
    required DateTime Function() clock,
    required Duration Function() monotonicClock,
  }) : this._withCustomTransport(
          identityService: identityService,
          nwcStore: nwcStore,
          journalContinuity: journalContinuity,
          relayService: relayService,
          maxIssuedActions: maxIssuedActions,
          maxConcurrentAttempts: maxConcurrentAttempts,
          isRoutingValid: isRoutingValid,
          readRoutingGeneration: readRoutingGeneration,
          addRoutingListener: addRoutingListener,
          removeRoutingListener: removeRoutingListener,
          isApprovedConfiguredRelay: isApprovedConfiguredRelay,
          isApprovedWalletRelay: isApprovedWalletRelay,
          relayAdapterFactory: relayAdapterFactory,
          relayRouteFactory: relayRouteFactory,
          providerLookup: providerHttpsLookup,
          callbackLookup: providerHttpsLookup,
          bolt11Probe: bolt11Probe,
          sqliteProbe: sqliteProbe,
          clock: clock,
          monotonicClock: monotonicClock,
          providerSuccessTtl: const Duration(minutes: 10),
          providerFailureTtl: const Duration(seconds: 30),
          providerTimeout: const Duration(seconds: 8),
        );

  OutgoingZapPaymentCoordinator._withCustomTransport({
    required IdentityService identityService,
    required NwcStore nwcStore,
    required ZapNwcJournalContinuity journalContinuity,
    required RelayService relayService,
    required this.maxIssuedActions,
    required this.maxConcurrentAttempts,
    required bool Function() isRoutingValid,
    required int Function() readRoutingGeneration,
    required void Function(VoidCallback) addRoutingListener,
    required void Function(VoidCallback) removeRoutingListener,
    required bool Function(String) isApprovedConfiguredRelay,
    required bool Function(String) isApprovedWalletRelay,
    required ZapRelayAdapter Function() relayAdapterFactory,
    required NwcRelayRoute Function() relayRouteFactory,
    required ZapProviderLookup providerLookup,
    required ZapInvoiceCallbackLookup callbackLookup,
    required Bolt11NativeRuntimeStatus Function() bolt11Probe,
    required ZapSqliteRuntimeStatus Function() sqliteProbe,
    required DateTime Function() clock,
    required Duration Function() monotonicClock,
    required Duration providerSuccessTtl,
    required Duration providerFailureTtl,
    required Duration providerTimeout,
    Future<void> Function()? beforeJournalReserveForTesting,
    Future<void> Function()? afterJournalReserveForTesting,
  })  : _identityService = identityService,
        _nwcStore = nwcStore,
        _journalContinuity = journalContinuity,
        _relayService = relayService,
        _isRoutingValid = isRoutingValid,
        _readRoutingGeneration = readRoutingGeneration,
        _addRoutingListener = addRoutingListener,
        _removeRoutingListener = removeRoutingListener,
        _isApprovedConfiguredRelay = isApprovedConfiguredRelay,
        _isApprovedWalletRelay = isApprovedWalletRelay,
        _relayAdapterFactory = relayAdapterFactory,
        _relayRouteFactory = relayRouteFactory,
        _callbackLookup = callbackLookup,
        _bolt11Probe = bolt11Probe,
        _sqliteProbe = sqliteProbe,
        _clock = clock,
        _monotonicClock = monotonicClock,
        _beforeJournalReserveForTesting = beforeJournalReserveForTesting,
        _afterJournalReserveForTesting = afterJournalReserveForTesting,
        _resolver = ZapProviderResolver(
          lookup: providerLookup,
          routingGeneration: readRoutingGeneration,
          clock: clock,
          monotonicClock: monotonicClock,
          successTtl: providerSuccessTtl,
          failureTtl: providerFailureTtl,
          timeout: providerTimeout,
        ) {
    if (maxIssuedActions < 1 || maxConcurrentAttempts < 1) {
      throw ArgumentError('Invalid coordinator capacity limits.');
    }
  }

  final IdentityService _identityService;
  final NwcStore _nwcStore;
  final ZapNwcJournalContinuity _journalContinuity;
  final RelayService _relayService;
  final int maxIssuedActions;
  final int maxConcurrentAttempts;

  final bool Function() _isRoutingValid;
  final int Function() _readRoutingGeneration;
  final void Function(VoidCallback) _addRoutingListener;
  final void Function(VoidCallback) _removeRoutingListener;
  final bool Function(String) _isApprovedConfiguredRelay;
  final bool Function(String) _isApprovedWalletRelay;
  final ZapRelayAdapter Function() _relayAdapterFactory;
  final NwcRelayRoute Function() _relayRouteFactory;
  final ZapInvoiceCallbackLookup _callbackLookup;
  final Bolt11NativeRuntimeStatus Function() _bolt11Probe;
  final ZapSqliteRuntimeStatus Function() _sqliteProbe;
  final DateTime Function() _clock;
  final Duration Function() _monotonicClock;
  final Future<void> Function()? _beforeJournalReserveForTesting;
  final Future<void> Function()? _afterJournalReserveForTesting;
  final ZapProviderResolver _resolver;

  final LinkedHashMap<String, NostrEvent> _latestObservedProfiles =
      LinkedHashMap<String, NostrEvent>();
  final Map<String, int> _authorProfileRevisions = <String, int>{};
  final Set<String> _blockedAuthors = <String>{};
  bool _blockedCapacityOverflow = false;

  int _issuedActions = 0;
  int _activeAttempts = 0;
  int _signerRevision = 0;
  int _walletRevision = 0;

  int get activeAttempts => _activeAttempts;
  int get signerRevision => _signerRevision;
  int get walletRevision => _walletRevision;

  static Duration Function() _defaultMonotonicClock() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  /// Increments the synchronous signer/account generation fence (including on
  /// an A -> B -> A account switch) so any in-flight attempt fails closed even
  /// after synchronous EOSE checks.
  void notifySignerChanged() {
    _signerRevision++;
  }

  /// Increments the synchronous wallet generation fence (including on
  /// disconnect or A -> B -> A wallet switch) so any in-flight attempt fails
  /// closed.
  void notifyWalletChanged() {
    _walletRevision++;
  }

  int _authorRevision(String pubkey) => _authorProfileRevisions[pubkey] ?? 0;

  void _bumpAuthorRevision(String pubkey) {
    _authorProfileRevisions[pubkey] = _authorRevision(pubkey) + 1;
  }

  void _recordBlockedAuthor(String pubkey) {
    if (_blockedAuthors.contains(pubkey)) {
      return;
    }
    if (_blockedAuthors.length >= _maxBlockedAuthors) {
      _blockedCapacityOverflow = true;
    } else {
      _blockedAuthors.add(pubkey);
    }
    _latestObservedProfiles.remove(pubkey);
    _bumpAuthorRevision(pubkey);
  }

  void _storeVerifiedLatestProfile(NostrEvent verified) {
    final author = verified.pubkey;
    if (_blockedAuthors.contains(author) || _blockedCapacityOverflow) {
      return;
    }
    final existing = _latestObservedProfiles[author];
    if (existing != null) {
      if (verified.id == existing.id) {
        // Refresh LRU order without bumping revision.
        _latestObservedProfiles.remove(author);
        _latestObservedProfiles[author] = existing;
        return;
      }
      final isNewer = verified.createdAt > existing.createdAt ||
          (verified.createdAt == existing.createdAt &&
              verified.id.compareTo(existing.id) < 0);
      if (!isNewer) {
        return;
      }
    }
    _latestObservedProfiles.remove(author);
    while (_latestObservedProfiles.length >= _maxRetainedProfiles) {
      _latestObservedProfiles.remove(_latestObservedProfiles.keys.first);
    }
    _latestObservedProfiles[author] = verified;
    _bumpAuthorRevision(author);
  }

  /// Pre-registers a kind-0 profile event observed elsewhere in the session so
  /// partial relay responses during payment preparation cannot roll back a
  /// newer profile. Oversized otherwise-plausible profiles permanently block
  /// the author for this coordinator instance.
  Future<bool> recordObservedProfile(NostrEvent candidate) async {
    final author = candidate.pubkey.toLowerCase();
    if (candidate.kind != 0 || !_hex64.hasMatch(author)) {
      return false;
    }
    if (_blockedCapacityOverflow || _blockedAuthors.contains(author)) {
      return false;
    }
    final prior = _latestObservedProfiles[author];
    final selected = await selectObservedZapProfiles(
      authors: {author},
      observed: [candidate],
      previous: [if (prior != null) prior],
      previouslyBlocked: {
        if (_blockedAuthors.contains(author)) author,
      },
    );
    if (!selected.inputWithinLimits ||
        selected.blockedAuthors.contains(author)) {
      _recordBlockedAuthor(author);
      return false;
    }
    final winner = selected.profiles[author];
    if (winner == null) {
      return false;
    }
    _storeVerifiedLatestProfile(winner);
    return true;
  }

  /// Issues one single-use [OutgoingZapAction] bound to this coordinator.
  OutgoingZapAction issueAction() {
    if (_issuedActions >= maxIssuedActions) {
      throw StateError('Outgoing zap action capacity exhausted.');
    }
    _issuedActions++;
    return OutgoingZapAction._(this);
  }

  /// Read-only reconciliation lookup against the existing canonical v3 journal.
  /// Never creates, migrates, or mutates journal files or continuity anchors.
  Future<OutgoingZapRecordedAttemptCheck> lookupRecordedAttempt({
    required String paymentHash,
  }) async {
    final normalizedHash = paymentHash.trim().toLowerCase();
    if (!_hex64.hasMatch(normalizedHash)) {
      return const OutgoingZapRecordedAttemptCheck._(
        continuityStatus: ZapNwcJournalContinuityStatus.unavailable,
      );
    }
    if (_sqliteProbe() != ZapSqliteRuntimeStatus.ready) {
      return const OutgoingZapRecordedAttemptCheck._(
        continuityStatus: ZapNwcJournalContinuityStatus.unavailable,
      );
    }
    final opened = await _journalContinuity.openExisting();
    if (opened.status != ZapNwcJournalContinuityStatus.ready ||
        opened.journal == null) {
      return OutgoingZapRecordedAttemptCheck._(
        continuityStatus: opened.status,
      );
    }
    final lookup = await opened.journal!.lookup(
      network: ZapInvoiceNetwork.bitcoin,
      paymentHash: normalizedHash,
    );
    return OutgoingZapRecordedAttemptCheck._(
      continuityStatus: ZapNwcJournalContinuityStatus.ready,
      lookup: lookup,
    );
  }

  /// Executes at most one guarded outgoing kind-1 NWC zap attempt for [action].
  Future<OutgoingZapPaymentOutcome> execute(
    OutgoingZapAction action,
    OutgoingZapPaymentRequest request,
  ) {
    if (!identical(action._coordinator, this) || action._used) {
      return Future.value(const OutgoingZapPaymentOutcome.alreadyUsed());
    }
    // Consume the action immediately: even a rejected or busy call cannot
    // reuse this token on a later tap.
    action._used = true;
    if (request._claimed) {
      return Future.value(
        const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.invalidInput,
        ),
      );
    }
    request._claimed = true;
    if (_activeAttempts >= maxConcurrentAttempts) {
      return Future.value(
        const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.coordinatorBusy,
        ),
      );
    }
    _activeAttempts++;
    final run = _CoordinatorAttemptRun(this, action, request);
    return run.execute().whenComplete(() {
      if (run.isSettledSynchronously) {
        _activeAttempts--;
      } else {
        unawaited(run.settled.whenComplete(() => _activeAttempts--));
      }
    });
  }

  Future<_VerifiedWalletSnapshot?> _loadVerifiedWalletSnapshot(
    String senderPubkey,
  ) async {
    try {
      if (!_hex64.hasMatch(senderPubkey)) {
        return null;
      }
      final loaded = await _nwcStore.load(senderPubkey);
      if (loaded == null) {
        return null;
      }
      final walletPubkey = loaded.walletPubkey.trim().toLowerCase();
      final secret = loaded.secret.trim().toLowerCase();
      if (!_hex64.hasMatch(walletPubkey) || !_hex64.hasMatch(secret)) {
        return null;
      }
      final uniqueRelays = <String>[];
      for (final raw in loaded.relays) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty || !_isApprovedWalletRelay(trimmed)) {
          return null;
        }
        if (!uniqueRelays.contains(trimmed)) {
          uniqueRelays.add(trimmed);
        }
      }
      if (uniqueRelays.isEmpty || uniqueRelays.length > _maxConfiguredRelays) {
        return null;
      }
      final encryption = await _nwcStore.loadEncryption(senderPubkey);
      final normalizedConnection = NwcConnection(
        walletPubkey: walletPubkey,
        relays: List<String>.unmodifiable(uniqueRelays),
        secret: secret,
      );
      // Verify secret derives a valid secp256k1 pubkey before any signing.
      if (!_hex64.hasMatch(normalizedConnection.clientPubkey.toLowerCase())) {
        return null;
      }
      return _VerifiedWalletSnapshot(
        connection: normalizedConnection,
        canonicalRelays: List<String>.unmodifiable(uniqueRelays),
        encryption: encryption,
        relayRoute: _relayRouteFactory(),
      );
    } catch (_) {
      return null;
    }
  }

  static bool _isValidProductionRelayUrl(
    String rawRelay, {
    required bool torEnabled,
  }) {
    if (rawRelay != rawRelay.trim() ||
        rawRelay.isEmpty ||
        rawRelay.length > 256 ||
        _controlOrWhitespace.hasMatch(rawRelay)) {
      return false;
    }
    final uri = Uri.tryParse(rawRelay);
    if (uri == null ||
        uri.scheme != 'wss' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return false;
    }
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host == 'localhost' ||
        host == 'home.arpa' ||
        host.endsWith('.home.arpa') ||
        host.endsWith('.localhost') ||
        host.endsWith('.local') ||
        host.endsWith('.internal')) {
      return false;
    }
    if (host.endsWith('.onion') && !torEnabled) {
      return false;
    }
    if (InternetAddress.tryParse(host) != null) {
      return false;
    }
    return true;
  }

  static bool _isValidLoopbackOrProductionRelayUrl(
    String rawRelay, {
    required bool torEnabled,
  }) {
    if (_isValidProductionRelayUrl(rawRelay, torEnabled: torEnabled)) {
      return true;
    }
    if (rawRelay != rawRelay.trim() ||
        rawRelay.isEmpty ||
        rawRelay.length > 256 ||
        _controlOrWhitespace.hasMatch(rawRelay)) {
      return false;
    }
    final uri = Uri.tryParse(rawRelay);
    if (uri == null || uri.userInfo.isNotEmpty || uri.hasFragment) {
      return false;
    }
    return uri.scheme == 'ws' &&
        uri.host == '127.0.0.1' &&
        uri.hasPort &&
        uri.port >= 1 &&
        uri.port <= 65535;
  }
}

class _CoordinatorAttemptRun {
  _CoordinatorAttemptRun(this.coordinator, this.action, this.request);

  final OutgoingZapPaymentCoordinator coordinator;
  final OutgoingZapAction action;
  final OutgoingZapPaymentRequest request;
  final List<Future<void>> _pending = <Future<void>>[];
  int _unfinishedPending = 0;

  bool get isSettledSynchronously =>
      _unfinishedPending == 0 && action._acquisitionControl.isSettled;

  Future<void> get settled => Future.wait<void>([
        action._acquisitionControl.settled,
        ..._pending,
      ]);

  void _trackBackground(Future<Object?> future) {
    _unfinishedPending++;
    final tracked = future
        .then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    )
        .whenComplete(() {
      _unfinishedPending--;
    });
    _pending.add(tracked);
  }

  Future<T?> _trackAndRaceCancel<T>(Future<T> future) {
    _unfinishedPending++;
    final safe = future
        .then<T?>(
      (value) => value,
      onError: (Object _, StackTrace __) => null,
    )
        .whenComplete(() {
      _unfinishedPending--;
    });
    _pending.add(safe.then<void>((_) {}));
    return Future.any<T?>([
      safe,
      action._cancelled.future.then<T?>((_) => null),
    ]);
  }

  static NostrEvent? _copyVerifiedEvent(
    NostrEvent event, {
    required int maxContentLength,
  }) {
    try {
      if (event.id.length != 64 ||
          event.pubkey.length != 64 ||
          event.sig.length != 128 ||
          event.content.length > maxContentLength ||
          event.tags.length > 128) {
        return null;
      }
      var tagTotal = 0;
      for (final tag in event.tags) {
        if (tag.isEmpty || tag.length > 16) return null;
        for (final item in tag) {
          if (item.length > 2048) return null;
          tagTotal += item.length;
          if (tagTotal > 32768) return null;
        }
      }
      final encoded = jsonEncode(event.toJson());
      final decoded = jsonDecode(encoded);
      if (decoded is! Map<String, dynamic>) return null;
      return NostrEvent.fromJsonVerified(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<OutgoingZapPaymentOutcome> execute() async {
    if (action.isCancelled) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        OutgoingZapStopReason.cancelled,
      );
    }
    if (request.overallTimeout <= Duration.zero ||
        request.overallTimeout > const Duration(minutes: 2) ||
        request.relayProfileTimeout <= Duration.zero ||
        request.callbackTimeout <= Duration.zero ||
        request.walletResponseTimeout <= Duration.zero ||
        request.amountMsats <= 0 ||
        request.amountMsats > _maxZapMsats ||
        request.comment.contains('\x00') ||
        utf8.encode(request.comment).length > _maxCommentUtf8Bytes) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        OutgoingZapStopReason.invalidInput,
      );
    }

    String? explicitExpectedSender;
    if (request.expectedSenderPubkey != null) {
      final normalized = request.expectedSenderPubkey!.trim().toLowerCase();
      if (!_hex64.hasMatch(normalized)) {
        return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.invalidInput,
        );
      }
      explicitExpectedSender = normalized;
    }

    final targetSnapshot = _copyVerifiedEvent(
      request.target,
      maxContentLength: 96000,
    );
    if (targetSnapshot == null ||
        targetSnapshot.kind != 1 ||
        targetSnapshot.tags.any((t) => t.isNotEmpty && t[0] == 'zap')) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        OutgoingZapStopReason.invalidInput,
      );
    }

    NostrEvent? expectedProfileSnapshot;
    if (request.expectedRecipientProfile != null) {
      expectedProfileSnapshot = _copyVerifiedEvent(
        request.expectedRecipientProfile!,
        maxContentLength: 16384,
      );
      if (expectedProfileSnapshot == null ||
          expectedProfileSnapshot.kind != 0 ||
          expectedProfileSnapshot.pubkey != targetSnapshot.pubkey) {
        return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.invalidInput,
        );
      }
    }

    if (!coordinator._isRoutingValid()) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        OutgoingZapStopReason.routingUnavailable,
      );
    }

    final initialRoutingGen = coordinator._readRoutingGeneration();
    final configuredRelayUris = <Uri>{};
    final configuredRelayStrings = <String>[];
    for (final raw in request.configuredRelays) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (!coordinator._isApprovedConfiguredRelay(trimmed)) {
        final maybeOnion = Uri.tryParse(trimmed)?.host.toLowerCase() ?? '';
        return OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          maybeOnion.endsWith('.onion')
              ? OutgoingZapStopReason.routingUnavailable
              : OutgoingZapStopReason.invalidInput,
        );
      }
      final uri = Uri.tryParse(trimmed);
      if (uri == null) {
        return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.invalidInput,
        );
      }
      if (configuredRelayUris.add(uri)) {
        configuredRelayStrings.add(trimmed);
      }
    }
    if (configuredRelayUris.isEmpty ||
        configuredRelayUris.length > _maxConfiguredRelays) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        OutgoingZapStopReason.invalidInput,
      );
    }

    // Native FFI runtime gates (must pass before opening journals or signing).
    if (coordinator._bolt11Probe() != Bolt11NativeRuntimeStatus.ready ||
        coordinator._sqliteProbe() != ZapSqliteRuntimeStatus.ready) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        OutgoingZapStopReason.nativeRuntimeUnavailable,
      );
    }

    if (coordinator._identityService.isMutatingCredentials) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.signerUnavailableOrChanged);
    }
    if (coordinator._nwcStore.isMutatingCredentials) {
      return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.walletUnavailableOrChanged);
    }
    final initialIdentityMutation =
        coordinator._identityService.mutationGeneration;
    final initialWalletMutation = coordinator._nwcStore.mutationGeneration;
    final initialSignerRev = coordinator._signerRevision;
    final initialWalletRev = coordinator._walletRevision;
    final startMono = coordinator._monotonicClock();
    final startWall = coordinator._clock();
    var lastMono = startMono;
    var lastWall = startWall;
    var routingTripped = false;
    var signerChangedObserved = false;
    var walletChangedObserved = false;
    var profileChangedObserved = false;
    int? lockedAuthorProfileRev;

    void onRoutingChanged() {
      if (!coordinator._isRoutingValid() ||
          coordinator._readRoutingGeneration() != initialRoutingGen) {
        routingTripped = true;
        action.cancel();
      }
    }

    coordinator._addRoutingListener(onRoutingChanged);
    final deadlineTimer = Timer(request.overallTimeout, action.cancel);

    var reserveEntered = false;
    var reserveSettledCleanly = false;
    var reservationCommitted = false;
    ZapNwcJournalResult? reserveResult;
    String? localSignedRequestId;

    bool isContextStillCurrent() {
      final nowMono = coordinator._monotonicClock();
      final nowWall = coordinator._clock();
      if (nowMono < lastMono || nowWall.isBefore(lastWall)) {
        return false;
      }
      lastMono = nowMono;
      lastWall = nowWall;
      if (routingTripped ||
          !coordinator._isRoutingValid() ||
          coordinator._readRoutingGeneration() != initialRoutingGen) {
        routingTripped = true;
        return false;
      }
      if ((coordinator._signerRevision != initialSignerRev ||
          coordinator._identityService.mutationGeneration !=
              initialIdentityMutation ||
          coordinator._identityService.isMutatingCredentials)) {
        signerChangedObserved = true;
        return false;
      }
      if ((coordinator._walletRevision != initialWalletRev ||
          coordinator._nwcStore.mutationGeneration != initialWalletMutation ||
          coordinator._nwcStore.isMutatingCredentials)) {
        walletChangedObserved = true;
        return false;
      }
      if (lockedAuthorProfileRev != null &&
          (coordinator._blockedCapacityOverflow ||
              coordinator._blockedAuthors.contains(targetSnapshot.pubkey) ||
              coordinator._authorRevision(targetSnapshot.pubkey) !=
                  lockedAuthorProfileRev)) {
        profileChangedObserved = true;
        return false;
      }
      if (action.isCancelled || nowMono - startMono >= request.overallTimeout) {
        return false;
      }
      return true;
    }

    OutgoingZapStopReason classifyContextStop(OutgoingZapStopReason fallback) {
      if (routingTripped ||
          !coordinator._isRoutingValid() ||
          coordinator._readRoutingGeneration() != initialRoutingGen) {
        return OutgoingZapStopReason.routingUnavailable;
      }
      if (signerChangedObserved ||
          (coordinator._signerRevision != initialSignerRev ||
              coordinator._identityService.mutationGeneration !=
                  initialIdentityMutation ||
              coordinator._identityService.isMutatingCredentials)) {
        return OutgoingZapStopReason.signerUnavailableOrChanged;
      }
      if (walletChangedObserved ||
          (coordinator._walletRevision != initialWalletRev ||
              coordinator._nwcStore.mutationGeneration !=
                  initialWalletMutation ||
              coordinator._nwcStore.isMutatingCredentials)) {
        return OutgoingZapStopReason.walletUnavailableOrChanged;
      }
      if (profileChangedObserved ||
          (lockedAuthorProfileRev != null &&
              coordinator._authorRevision(targetSnapshot.pubkey) !=
                  lockedAuthorProfileRev)) {
        return OutgoingZapStopReason.profileUnavailableOrChanged;
      }
      if (action.isCancelled ||
          coordinator._monotonicClock() - startMono >= request.overallTimeout) {
        return OutgoingZapStopReason.cancelled;
      }
      return fallback;
    }

    OutgoingZapPaymentOutcome preOrPostReserveFailure(
      OutgoingZapStopReason preReserveReason,
    ) {
      if (action._publicationControl.publicationAttempted || reserveEntered) {
        return OutgoingZapPaymentOutcome.unknownOutcome(
          reservationCommitted: reservationCommitted,
          publicationAttempted: action._publicationControl.publicationAttempted,
        );
      }
      return OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        classifyContextStop(preReserveReason),
      );
    }

    try {
      if (!isContextStillCurrent()) {
        return preOrPostReserveFailure(OutgoingZapStopReason.cancelled);
      }

      // 1. Open existing canonical v3 journal (never auto-provisioning).
      final openedJournal = await _trackAndRaceCancel(
        coordinator._journalContinuity.openExisting(),
      );
      if (openedJournal == null) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.journalUnavailable,
        );
      }
      switch (openedJournal.status) {
        case ZapNwcJournalContinuityStatus.ready:
          break;
        case ZapNwcJournalContinuityStatus.uninitialized:
          return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
            OutgoingZapStopReason.journalUninitialized,
          );
        case ZapNwcJournalContinuityStatus.continuityBroken:
          return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
            OutgoingZapStopReason.journalContinuityBroken,
          );
        case ZapNwcJournalContinuityStatus.busy:
          return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
            OutgoingZapStopReason.journalBusy,
          );
        case ZapNwcJournalContinuityStatus.invalidPath:
        case ZapNwcJournalContinuityStatus.unavailable:
          return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
            OutgoingZapStopReason.journalUnavailable,
          );
      }
      final journal = openedJournal.journal;
      if (journal == null || !isContextStillCurrent()) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.journalUnavailable,
        );
      }

      // 2. Snapshot and verify active Nostr signer and per-account NWC wallet.
      final initialIdentity = await _trackAndRaceCancel(
        coordinator._identityService.currentIdentity(),
      );
      final senderPubkey = initialIdentity?.pubkey.trim().toLowerCase();
      if (senderPubkey == null ||
          !_hex64.hasMatch(senderPubkey) ||
          (explicitExpectedSender != null &&
              senderPubkey != explicitExpectedSender)) {
        signerChangedObserved = true;
        return preOrPostReserveFailure(
          OutgoingZapStopReason.signerUnavailableOrChanged,
        );
      }

      final initialWallet = await _trackAndRaceCancel(
        coordinator._loadVerifiedWalletSnapshot(senderPubkey),
      );
      if (initialWallet == null) {
        walletChangedObserved = true;
        return preOrPostReserveFailure(
          OutgoingZapStopReason.walletUnavailableOrChanged,
        );
      }
      if (!isContextStillCurrent()) {
        return preOrPostReserveFailure(OutgoingZapStopReason.cancelled);
      }

      // 3. Multi-relay latest-profile collection with anti-rollback & anti-rotation.
      final recipientPubkey = targetSnapshot.pubkey;
      if (coordinator._blockedCapacityOverflow ||
          coordinator._blockedAuthors.contains(recipientPubkey)) {
        return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.profileUnavailableOrChanged,
        );
      }
      final retainedPrior =
          coordinator._latestObservedProfiles[recipientPubkey];
      final priorProfiles = <NostrEvent>[
        if (retainedPrior != null) retainedPrior,
        if (expectedProfileSnapshot != null &&
            expectedProfileSnapshot.id != retainedPrior?.id)
          expectedProfileSnapshot,
      ];

      final relayAdapter = coordinator._relayAdapterFactory();
      action._registerCancelHook(relayAdapter.cancel);
      final relaySnapshot = await _trackAndRaceCancel(
        relayAdapter.collect(
          configuredRelays: configuredRelayUris,
          authors: {recipientPubkey},
          targetIds: {targetSnapshot.id},
          previousProfiles: priorProfiles,
          previouslyBlocked: {
            if (coordinator._blockedAuthors.contains(recipientPubkey))
              recipientPubkey,
          },
          timeout: request.relayProfileTimeout,
        ),
      );
      if (relaySnapshot == null || !relaySnapshot.profiles.inputWithinLimits) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.profileUnavailableOrChanged,
        );
      }
      if (relaySnapshot.profiles.blockedAuthors.contains(recipientPubkey)) {
        coordinator._recordBlockedAuthor(recipientPubkey);
        return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.profileUnavailableOrChanged,
        );
      }
      final selectedProfile = relaySnapshot.profiles.profiles[recipientPubkey];
      if (selectedProfile == null ||
          zapProviderUriFromProfile(selectedProfile) == null) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.profileUnavailableOrChanged,
        );
      }
      coordinator._storeVerifiedLatestProfile(selectedProfile);
      lockedAuthorProfileRev = coordinator._authorRevision(recipientPubkey);

      // Refuse both relay rollback (handled by priorProfiles) AND silent
      // mid-confirmation profile/lud16 rotation relative to expected snapshot.
      if (expectedProfileSnapshot != null &&
          selectedProfile.id != expectedProfileSnapshot.id) {
        return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.profileUnavailableOrChanged,
        );
      }
      if (!isContextStillCurrent()) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.profileUnavailableOrChanged,
        );
      }

      // 4. Build & sign kind-9734 zap request, then re-verify signer, wallet,
      //    and routing continuity across external signing (Amber / bunker).
      final List<List<String>> requestTags;
      try {
        requestTags = buildZapRequestTags(
          recipientPubkeyHex: recipientPubkey,
          amountMsats: request.amountMsats,
          relays: configuredRelayStrings,
          eventId: targetSnapshot.id,
        );
      } on FormatException {
        return const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.invalidInput,
        );
      }

      final createdAt = coordinator._clock().millisecondsSinceEpoch ~/ 1000;
      final rawSignedRequest = await _trackAndRaceCancel(
        coordinator._identityService.signEvent(
          kind: 9734,
          content: request.comment,
          tags: requestTags,
          createdAt: createdAt,
        ),
      );
      if (rawSignedRequest == null || !isContextStillCurrent()) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.requestSigningOrInspectionFailed,
        );
      }

      final postSignIdentity = await _trackAndRaceCancel(
        coordinator._identityService.currentIdentity(),
      );
      if (postSignIdentity?.pubkey.trim().toLowerCase() != senderPubkey) {
        signerChangedObserved = true;
        return preOrPostReserveFailure(
          OutgoingZapStopReason.signerUnavailableOrChanged,
        );
      }
      final postSignWallet = await _trackAndRaceCancel(
        coordinator._loadVerifiedWalletSnapshot(senderPubkey),
      );
      if (postSignWallet == null ||
          !initialWallet.matchesSameWalletAndConfig(postSignWallet)) {
        walletChangedObserved = true;
        return preOrPostReserveFailure(
          OutgoingZapStopReason.walletUnavailableOrChanged,
        );
      }

      final verifiedZapRequest = _copyVerifiedEvent(
        rawSignedRequest,
        maxContentLength: 8192,
      );
      if (verifiedZapRequest == null ||
          inspectOutgoingZapRequest(
                target: targetSnapshot,
                recipientProfile: selectedProfile,
                zapRequest: verifiedZapRequest,
                expectedSenderPubkey: senderPubkey,
                expectedMsats: request.amountMsats,
                now: coordinator._clock(),
              ) ==
              null ||
          !isContextStillCurrent()) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.requestSigningOrInspectionFailed,
        );
      }

      // 5. Pinned HTTPS/Tor provider discovery + callback + BOLT11 inspection.
      final prepared = await acquireOutgoingZapInvoice(
        target: targetSnapshot,
        recipientProfile: selectedProfile,
        zapRequest: verifiedZapRequest,
        expectedSenderPubkey: senderPubkey,
        expectedMsats: request.amountMsats,
        expectedNetwork: ZapInvoiceNetwork.bitcoin,
        resolver: coordinator._resolver,
        callbackLookup: coordinator._callbackLookup,
        routingGeneration: coordinator._readRoutingGeneration,
        isStillCurrent: isContextStillCurrent,
        clock: coordinator._clock,
        callbackTimeout: request.callbackTimeout,
        control: action._acquisitionControl,
      );
      if (prepared == null || !isContextStillCurrent()) {
        return preOrPostReserveFailure(
          OutgoingZapStopReason.invoiceAcquisitionFailed,
        );
      }

      // 6. Synchronous post-EOSE publication gate (zero awaits before sink.add).
      bool finalSafetyGate() {
        if (!reservationCommitted ||
            reserveResult != ZapNwcJournalResult.reserved ||
            localSignedRequestId == null ||
            !_hex64.hasMatch(localSignedRequestId!) ||
            !isContextStillCurrent()) {
          return false;
        }
        return prepared.isStillValid(
          target: targetSnapshot,
          recipientProfile: selectedProfile,
          zapRequest: verifiedZapRequest,
          resolver: coordinator._resolver,
          currentRoutingGeneration: coordinator._readRoutingGeneration(),
          isCallerCurrent: isContextStillCurrent(),
          now: coordinator._clock(),
        );
      }

      // 7. Single-attempt journal reservation + guarded NWC pay_invoice.
      final response = await sendNwcRequest(
        connection: initialWallet.connection,
        relayService: coordinator._relayService,
        method: 'pay_invoice',
        params: {'invoice': prepared.invoice},
        encryption: initialWallet.encryption,
        overallTimeout: request.walletResponseTimeout,
        publicationControl: action._publicationControl,
        relayRoute: initialWallet.relayRoute,
        beforePublicationAttempt: finalSafetyGate,
        beforePublish: (requestId) {
          Future<bool> verifyLiveAndReserve() async {
            if (!_hex64.hasMatch(requestId) || !isContextStillCurrent()) {
              return false;
            }
            // Re-verify live signer and wallet state right before journal I/O.
            final currentIdentity =
                await coordinator._identityService.currentIdentity();
            if (currentIdentity?.pubkey.trim().toLowerCase() != senderPubkey) {
              signerChangedObserved = true;
              return false;
            }
            final currentWallet =
                await coordinator._loadVerifiedWalletSnapshot(senderPubkey);
            if (currentWallet == null ||
                !initialWallet.matchesSameWalletAndConfig(currentWallet)) {
              walletChangedObserved = true;
              return false;
            }
            final holdBefore = coordinator._beforeJournalReserveForTesting;
            if (holdBefore != null) {
              await holdBefore();
            }
            if (!isContextStillCurrent() ||
                !prepared.isStillValid(
                  target: targetSnapshot,
                  recipientProfile: selectedProfile,
                  zapRequest: verifiedZapRequest,
                  resolver: coordinator._resolver,
                  currentRoutingGeneration:
                      coordinator._readRoutingGeneration(),
                  isCallerCurrent: isContextStillCurrent(),
                  now: coordinator._clock(),
                )) {
              return false;
            }

            // Crossing into journal.reserve: any unsettled interruption after
            // this line must be treated as unknownOutcome, never clean stop.
            reserveEntered = true;
            localSignedRequestId = requestId;
            final result = await journal.reserve(
              network: prepared.invoiceInspection.network,
              paymentHash: prepared.invoiceInspection.paymentHash,
              walletPubkey: initialWallet.connection.walletPubkey,
              requestId: requestId,
            );
            reserveResult = result;
            reserveSettledCleanly = true;
            if (result == ZapNwcJournalResult.reserved) {
              reservationCommitted = true;
            }

            final holdAfter = coordinator._afterJournalReserveForTesting;
            if (holdAfter != null) {
              await holdAfter();
            }

            return result == ZapNwcJournalResult.reserved &&
                isContextStillCurrent() &&
                prepared.isStillValid(
                  target: targetSnapshot,
                  recipientProfile: selectedProfile,
                  zapRequest: verifiedZapRequest,
                  resolver: coordinator._resolver,
                  currentRoutingGeneration:
                      coordinator._readRoutingGeneration(),
                  isCallerCurrent: isContextStillCurrent(),
                  now: coordinator._clock(),
                );
          }

          final op = verifyLiveAndReserve();
          _trackBackground(op);
          return op;
        },
      );

      if (!action._publicationControl.publicationAttempted) {
        return _classifyUnpublishedOutcome(
          reserveEntered: reserveEntered,
          reserveSettledCleanly: reserveSettledCleanly,
          reservationCommitted: reservationCommitted,
          reserveResult: reserveResult,
          classifyContextStop: classifyContextStop,
        );
      }

      final requestId = localSignedRequestId;
      if (requestId != null &&
          isContextStillCurrent() &&
          inspectZapNwcResponse(
                response: response,
                expectedRequestId: requestId,
                expectedPaymentHash: prepared.invoiceInspection.paymentHash,
              ) ==
              ZapNwcResponseObservation.matchingPreimage) {
        return const OutgoingZapPaymentOutcome.matchingPreimageObserved();
      }
      return OutgoingZapPaymentOutcome.unknownOutcome(
        reservationCommitted: reservationCommitted,
        publicationAttempted: true,
      );
    } catch (_) {
      if (action._publicationControl.publicationAttempted) {
        return OutgoingZapPaymentOutcome.unknownOutcome(
          reservationCommitted: reservationCommitted,
          publicationAttempted: true,
        );
      }
      return _classifyUnpublishedOutcome(
        reserveEntered: reserveEntered,
        reserveSettledCleanly: reserveSettledCleanly,
        reservationCommitted: reservationCommitted,
        reserveResult: reserveResult,
        classifyContextStop: classifyContextStop,
      );
    } finally {
      deadlineTimer.cancel();
      coordinator._removeRoutingListener(onRoutingChanged);
      action.cancel();
    }
  }

  static OutgoingZapPaymentOutcome _classifyUnpublishedOutcome({
    required bool reserveEntered,
    required bool reserveSettledCleanly,
    required bool reservationCommitted,
    required ZapNwcJournalResult? reserveResult,
    required OutgoingZapStopReason Function(OutgoingZapStopReason)
        classifyContextStop,
  }) {
    if (!reserveEntered) {
      return OutgoingZapPaymentOutcome.stoppedBeforeReservation(
        classifyContextStop(OutgoingZapStopReason.cancelled),
      );
    }
    if (!reserveSettledCleanly || reserveResult == null) {
      return OutgoingZapPaymentOutcome.unknownOutcome(
        reservationCommitted: reservationCommitted,
        publicationAttempted: false,
      );
    }
    return switch (reserveResult) {
      ZapNwcJournalResult.reserved =>
        const OutgoingZapPaymentOutcome.unknownOutcome(
          reservationCommitted: true,
          publicationAttempted: false,
        ),
      ZapNwcJournalResult.duplicate ||
      ZapNwcJournalResult.requestConflict =>
        const OutgoingZapPaymentOutcome.duplicateBlocked(),
      ZapNwcJournalResult.busy =>
        const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.journalBusy,
        ),
      ZapNwcJournalResult.full =>
        const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.journalFull,
        ),
      // The worker may have committed even when its result cannot be observed.
      // Never turn an unavailable acknowledgement into a clean pre-reserve stop.
      ZapNwcJournalResult.unavailable =>
        const OutgoingZapPaymentOutcome.unknownOutcome(
          reservationCommitted: false,
          publicationAttempted: false,
        ),
      ZapNwcJournalResult.created ||
      ZapNwcJournalResult.invalid =>
        const OutgoingZapPaymentOutcome.stoppedBeforeReservation(
          OutgoingZapStopReason.journalUnavailable,
        ),
    };
  }
}
