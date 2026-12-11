import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_nwc_response_inspection.dart';
import 'package:molstr/core/payments/zap_outgoing_invoice_acquisition.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';

import 'zap_loopback_nwc_bridge.dart';

final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// Test-only result. None of these values is proof of settlement or permission
/// to retry. This prototype is not an app coordinator or production payment API.
enum GuardedFixtureResult { stopped, unknown, matchingObservation, alreadyUsed }

/// Simulated app context. Tests must increment revisions on EVERY change,
/// including a change back. No actual lifecycle or globally latest profile is
/// observed here. The synthetic clocks are controlled entirely by the test.
class GuardedFixtureContext {
  GuardedFixtureContext({
    required this.sender,
    required this.profileId,
    required this.wallTime,
    this.tick = 0,
  });

  String sender;
  String profileId;
  DateTime wallTime;
  int tick;
  int senderRevision = 0;
  int profileRevision = 0;
  int walletRevision = 0;
  int routingRevision = 0;
}

/// One token, usable once for the lifetime of its owner. Tokens are never
/// evicted. The bounded owner is in-memory only, not cross-process protection.
class FixtureAction {
  FixtureAction._(this._owner);

  final GuardedFixtureOwner _owner;
  final NwcPublicationControl _control = NwcPublicationControl();
  final ZapOutgoingAcquisitionControl _acquisitionControl =
      ZapOutgoingAcquisitionControl();
  final Completer<void> _cancelled = Completer<void>();
  bool _used = false;

  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    _acquisitionControl.cancel();
    _control.cancel();
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
    }
  }
}

/// One owner coordinates only callers that share THIS object and isolate. It
/// bounds admitted operations, never reuses a token, and retains its active
/// slot while a cancelled, non-cooperative fixture operation is still pending.
class GuardedFixtureOwner {
  GuardedFixtureOwner({this.maxActions = 64, this.maxActive = 1}) {
    if (maxActions < 1 || maxActive < 1) {
      throw ArgumentError('Invalid limits');
    }
  }

  final int maxActions;
  final int maxActive;
  int _issued = 0;
  int _active = 0;

  int get active => _active;

  FixtureAction issue() {
    if (_issued >= maxActions) {
      throw StateError('Action capacity exhausted');
    }
    _issued++;
    return FixtureAction._(this);
  }

  Future<GuardedFixtureResult> start(
    FixtureAction action,
    GuardedFixtureInput input,
  ) {
    if (!identical(action._owner, this) || action._used) {
      return Future.value(GuardedFixtureResult.alreadyUsed);
    }
    // Even a rejected or busy start consumes this action: another tap cannot
    // silently create a new invoice or a second operation for the same action.
    action._used = true;
    if (_active >= maxActive || input._claimed) {
      return Future.value(GuardedFixtureResult.stopped);
    }
    input._claimed = true;
    _active++;
    final run = _FixtureRun(action, input);
    return run.execute().whenComplete(() {
      // Do not free a slot while non-cooperative fixture/journal work is still
      // running, even if cancellation made the visible operation finish first.
      unawaited(run.settled.then((_) => _active--));
    });
  }
}

/// Deterministic in-memory provider/callback fixture implementing the real
/// resolver and callback lookup contracts with optional non-cooperative stalls.
class GuardedFakeProvider {
  GuardedFakeProvider({
    required this.profileId,
    required this.invoice,
    required this.providerBody,
    this.routingRevision = 0,
    this.callbackStatusCode = 200,
    this.callbackBodyOverride,
    this.sentRequestOverride,
    this.providerHold,
    this.callbackHold,
  });

  final String profileId;
  final int routingRevision;
  final String invoice;
  final String providerBody;
  final int callbackStatusCode;
  final String? callbackBodyOverride;
  final String? sentRequestOverride;
  final Future<void>? providerHold;
  final Future<void>? callbackHold;
  final Completer<void> providerStarted = Completer<void>();
  final Completer<void> callbackStarted = Completer<void>();
}

class _NonCooperativeOperation implements ZapProviderLookupOperation {
  _NonCooperativeOperation(this.result);

  @override
  final Future<ZapProviderLookupResponse> result;

  @override
  void cancel() {
    // Intentionally non-cooperative so unit tests verify active-slot retention
    // when an underlying worker or stall does not abort immediately on cancel.
  }
}

class _FakeProviderAdapter
    implements ZapProviderLookup, ZapInvoiceCallbackLookup {
  _FakeProviderAdapter(this.provider);

  final GuardedFakeProvider provider;

  @override
  ZapProviderLookupOperation start(Uri url) {
    if (!provider.providerStarted.isCompleted) {
      provider.providerStarted.complete();
    }
    Future<ZapProviderLookupResponse> run() async {
      final hold = provider.providerHold;
      if (hold != null) {
        await hold;
      }
      return ZapProviderLookupResponse(
        statusCode: 200,
        body: provider.providerBody,
      );
    }

    return _NonCooperativeOperation(run());
  }

  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) {
    final sent = provider.sentRequestOverride ?? requestJson;
    final built = buildZapInvoiceCallbackUri(
      callback: callback,
      amountMsats: amountMsats,
      requestJson: sent,
    );
    if (built.queryParameters['nostr'] != requestJson) {
      throw const FormatException('Callback request bytes mismatch.');
    }
    if (!provider.callbackStarted.isCompleted) {
      provider.callbackStarted.complete();
    }
    Future<ZapProviderLookupResponse> run() async {
      final hold = provider.callbackHold;
      if (hold != null) {
        await hold;
      }
      return ZapProviderLookupResponse(
        statusCode: provider.callbackStatusCode,
        body: provider.callbackBodyOverride ??
            jsonEncode({'pr': provider.invoice}),
      );
    }

    return _NonCooperativeOperation(run());
  }
}

/// Single-use fixture input snapshotted before the first async step.
/// Accepts either real [resolver] + [callbackLookup] (e.g. pinned
/// [ZapProviderHttpsLookup] over local TLS / fake Tor SOCKS) or deterministic
/// [provider], and either IPv4 loopback or an explicit [relayRoute] with
/// disposable test keys.
class GuardedFixtureInput {
  GuardedFixtureInput({
    required this.target,
    required this.profile,
    required this.request,
    required this.expectedSender,
    required this.amountMsats,
    required this.network,
    required this.context,
    required this.journal,
    this.provider,
    this.resolver,
    this.callbackLookup,
    this.routingGeneration,
    this.relay,
    this.loopbackPort,
    this.nwcConnection,
    this.relayRoute,
    this.deadlineTicks = 100,
    this.timeout = const Duration(seconds: 5),
    this.callbackTimeout = const Duration(seconds: 5),
    this.responseTimeout = const Duration(milliseconds: 350),
    this.holdBeforeReserve,
    this.holdAfterReserve,
  });

  final NostrEvent target;
  final NostrEvent profile;
  final NostrEvent request;
  final String expectedSender;
  final int amountMsats;
  final ZapInvoiceNetwork network;
  final GuardedFixtureContext context;
  final GuardedFakeProvider? provider;
  final ZapProviderResolver? resolver;
  final ZapInvoiceCallbackLookup? callbackLookup;
  final int Function()? routingGeneration;
  final ZapNwcAttemptJournal journal;
  final LocalFakeNwcRelay? relay;
  final int? loopbackPort;
  final NwcConnection? nwcConnection;
  final NwcRelayRoute? relayRoute;
  final int deadlineTicks;
  final Duration timeout;
  final Duration callbackTimeout;
  final Duration responseTimeout;

  /// Controlled test stalls simulating non-cancellable worker timing around
  /// journal reservation (e.g., late commit after cancel or conflict races).
  final Future<void>? holdBeforeReserve;
  final Future<void>? holdAfterReserve;

  final Completer<void> reservationStarted = Completer<void>();
  final Completer<void> reservationReturned = Completer<void>();
  final Completer<void> reservationSettled = Completer<void>();

  bool _claimed = false;
  ZapNwcJournalResult? _reservationResult;
  String? _signedRequestId;
  int _finalGateCalls = 0;

  ZapNwcJournalResult? get reservationResult => _reservationResult;
  String? get signedRequestId => _signedRequestId;
  int get finalGateCalls => _finalGateCalls;

  (NwcConnection, NwcRelayRoute)? _validatedNwcTarget() {
    if (nwcConnection != null) {
      if (relay != null || loopbackPort != null || relayRoute == null) {
        return null;
      }
      final allowedWalletPubkeys = <String>{
        bip340.getPublicKey(testWalletSecret),
        bip340.getPublicKey(testSecondWalletSecret),
      };
      if (!allowedWalletPubkeys.contains(nwcConnection!.walletPubkey) ||
          nwcConnection!.secret != testClientSecret ||
          nwcConnection!.relays.isEmpty) {
        return null;
      }
      return (
        NwcConnection(
          walletPubkey: nwcConnection!.walletPubkey,
          relays: List<String>.unmodifiable(nwcConnection!.relays),
          secret: nwcConnection!.secret,
        ),
        relayRoute!,
      );
    }
    if ((relay == null) == (loopbackPort == null)) {
      return null;
    }
    late final int port;
    if (relay != null) {
      final server = relay!.server;
      if (!server.address.isLoopback ||
          server.address.type != InternetAddressType.IPv4 ||
          server.address.address != '127.0.0.1' ||
          server.port <= 0 ||
          server.port > 65535) {
        return null;
      }
      port = server.port;
    } else {
      port = loopbackPort!;
      if (port <= 0 || port > 65535) {
        return null;
      }
    }
    return (
      NwcConnection(
        walletPubkey: bip340.getPublicKey(testWalletSecret),
        relays: ['ws://127.0.0.1:$port'],
        secret: testClientSecret,
      ),
      relayRoute ?? NwcRelayRoute.loopbackForTesting(),
    );
  }
}

class _FixtureRun {
  _FixtureRun(this.action, this.input);

  final FixtureAction action;
  final GuardedFixtureInput input;
  final List<Future<void>> _pending = [];

  Future<void> get settled async {
    // Any late failures are consumed. The owner retains its bounded slot until
    // every worker it started has settled; it does not authorize another send.
    await Future.wait([
      action._acquisitionControl.settled,
      ..._pending,
    ]);
  }

  NostrEvent? _copy(NostrEvent event) {
    try {
      return NostrEvent.fromJsonVerified(
        jsonDecode(jsonEncode(event.toJson())) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  Future<GuardedFixtureResult> execute() async {
    final context = input.context;
    final tick = context.tick;
    final wall = context.wallTime;
    final senderRev = context.senderRevision;
    final profileRev = context.profileRevision;
    final walletRev = context.walletRevision;
    final routeRev = context.routingRevision;
    final nwcTarget = input._validatedNwcTarget();
    final elapsed = Stopwatch()..start();
    final timer = Timer(input.timeout, action.cancel);
    // Deep-copy and reverify before the first await; caller tag lists are mutable.
    final target = _copy(input.target);
    final profile = _copy(input.profile);
    final request = _copy(input.request);
    var reserveStarted = false;
    String? localSignedRequestId;
    ZapNwcJournalResult? localReservationResult;
    var lastTick = tick;
    var lastWall = wall;

    final hasFakeProvider = input.provider != null;
    final hasRealTransport =
        input.resolver != null && input.callbackLookup != null;
    final transportConfigValid = hasFakeProvider != hasRealTransport &&
        !(hasFakeProvider &&
            (input.resolver != null || input.callbackLookup != null));

    bool current() {
      if (context.tick < lastTick || context.wallTime.isBefore(lastWall)) {
        return false;
      }
      lastTick = context.tick;
      lastWall = context.wallTime;
      return !action.isCancelled &&
          elapsed.elapsed < input.timeout &&
          input.deadlineTicks > 0 &&
          context.tick - tick < input.deadlineTicks &&
          context.sender == input.expectedSender &&
          context.profileId == profile?.id &&
          context.senderRevision == senderRev &&
          context.profileRevision == profileRev &&
          context.walletRevision == walletRev &&
          context.routingRevision == routeRev;
    }

    GuardedFixtureResult stopped() =>
        (reserveStarted || action._control.publicationAttempted)
            ? GuardedFixtureResult.unknown
            : GuardedFixtureResult.stopped;

    try {
      if (!transportConfigValid ||
          target == null ||
          profile == null ||
          request == null ||
          nwcTarget == null ||
          input.timeout <= Duration.zero ||
          input.callbackTimeout <= Duration.zero ||
          input.responseTimeout <= Duration.zero ||
          !current()) {
        return stopped();
      }

      late final ZapProviderResolver activeResolver;
      late final ZapInvoiceCallbackLookup activeCallbackLookup;
      late final int Function() readRoutingGeneration;
      if (hasFakeProvider) {
        final fake = input.provider!;
        if (fake.profileId != profile.id || fake.routingRevision != routeRev) {
          return stopped();
        }
        final adapter = _FakeProviderAdapter(fake);
        readRoutingGeneration = () => context.routingRevision;
        activeResolver = ZapProviderResolver(
          lookup: adapter,
          routingGeneration: readRoutingGeneration,
          clock: () => context.wallTime,
          monotonicClock: () => Duration(milliseconds: context.tick * 10),
          // Let input.timeout govern deterministic unit stall deadlines.
          timeout: const Duration(hours: 1),
          successTtl: const Duration(hours: 24),
        );
        activeCallbackLookup = adapter;
      } else {
        activeResolver = input.resolver!;
        activeCallbackLookup = input.callbackLookup!;
        readRoutingGeneration =
            input.routingGeneration ?? () => context.routingRevision;
      }

      final initialRoutingGen = readRoutingGeneration();
      final prepared = await acquireOutgoingZapInvoice(
        target: target,
        recipientProfile: profile,
        zapRequest: request,
        expectedSenderPubkey: input.expectedSender,
        expectedMsats: input.amountMsats,
        expectedNetwork: input.network,
        resolver: activeResolver,
        callbackLookup: activeCallbackLookup,
        routingGeneration: readRoutingGeneration,
        isStillCurrent: () =>
            current() && readRoutingGeneration() == initialRoutingGen,
        clock: () => context.wallTime,
        callbackTimeout: input.callbackTimeout,
        control: action._acquisitionControl,
      );
      if (prepared == null ||
          !current() ||
          readRoutingGeneration() != initialRoutingGen) {
        return stopped();
      }
      final invoiceEvidence = prepared.invoiceInspection;

      bool finalSafetyCheck() {
        input._finalGateCalls++;
        if (localReservationResult != ZapNwcJournalResult.reserved ||
            localSignedRequestId == null ||
            !_hex64.hasMatch(localSignedRequestId!) ||
            !current()) {
          return false;
        }
        return prepared.isStillValid(
          target: target,
          recipientProfile: profile,
          zapRequest: request,
          resolver: activeResolver,
          currentRoutingGeneration: readRoutingGeneration(),
          isCallerCurrent: current(),
          now: context.wallTime,
        );
      }

      final (connection, activeRelayRoute) = nwcTarget;
      final response = await sendNwcRequest(
        connection: connection,
        relayService: RelayService(),
        method: 'pay_invoice',
        params: {'invoice': prepared.invoice},
        publicationControl: action._control,
        relayRoute: activeRelayRoute,
        overallTimeout: input.responseTimeout,
        beforePublicationAttempt: finalSafetyCheck,
        beforePublish: (id) {
          reserveStarted = true;
          if (!input.reservationStarted.isCompleted) {
            input.reservationStarted.complete();
          }
          Future<bool> reserveAndFence() async {
            try {
              if (!_hex64.hasMatch(id)) {
                localReservationResult = ZapNwcJournalResult.invalid;
                input._reservationResult = ZapNwcJournalResult.invalid;
                if (!input.reservationReturned.isCompleted) {
                  input.reservationReturned.complete();
                }
                return false;
              }
              localSignedRequestId = id;
              input._signedRequestId = id;
              final before = input.holdBeforeReserve;
              if (before != null) {
                await before;
              }
              final result = await input.journal.reserve(
                network: invoiceEvidence.network,
                paymentHash: invoiceEvidence.paymentHash,
                walletPubkey: connection.walletPubkey,
                requestId: id,
              );
              localReservationResult = result;
              input._reservationResult = result;
              if (!input.reservationReturned.isCompleted) {
                input.reservationReturned.complete();
              }
              final hold = input.holdAfterReserve;
              if (hold != null) {
                await hold;
              }
              return result == ZapNwcJournalResult.reserved &&
                  prepared.isStillValid(
                    target: target,
                    recipientProfile: profile,
                    zapRequest: request,
                    resolver: activeResolver,
                    currentRoutingGeneration: readRoutingGeneration(),
                    isCallerCurrent: current(),
                    now: context.wallTime,
                  );
            } finally {
              if (!input.reservationSettled.isCompleted) {
                input.reservationSettled.complete();
              }
            }
          }

          // Register the ENTIRE callback before returning it to the transport.
          // A late commit or delayed callback keeps the owner slot occupied.
          final operation = reserveAndFence();
          _pending.add(
            operation.then<void>(
              (_) {},
              onError: (Object _, StackTrace __) {},
            ),
          );
          return operation;
        },
      );
      if (!action._control.publicationAttempted) {
        return stopped();
      }
      final id = localSignedRequestId;
      if (id != null &&
          current() &&
          readRoutingGeneration() == initialRoutingGen &&
          inspectZapNwcResponse(
                response: response,
                expectedRequestId: id,
                expectedPaymentHash: invoiceEvidence.paymentHash,
              ) ==
              ZapNwcResponseObservation.matchingPreimage) {
        return GuardedFixtureResult.matchingObservation;
      }
      return GuardedFixtureResult.unknown;
    } catch (_) {
      return stopped();
    } finally {
      timer.cancel();
      action.cancel();
    }
  }
}
