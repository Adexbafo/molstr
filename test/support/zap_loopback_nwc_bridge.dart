// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_nwc_response_inspection.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;

import 'zap_fake_async_coordinator.dart';
import 'zap_fake_fixture_pipeline.dart';

// Public disposable keys only. Never use them for real funds or accounts.
const testWalletSecret =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const testSecondWalletSecret =
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
const testClientSecret =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

typedef FakeRelayAction = Future<void> Function(
    WebSocket socket, String subscription, NostrEvent request);

/// Only binds an OS-selected IPv4 loopback port. This is a fake relay/wallet;
/// it cannot pay an invoice and does not establish real provider compatibility.
class LocalFakeNwcRelay {
  LocalFakeNwcRelay._(this.server, this.onPublish, this.holdEose);
  final HttpServer server;
  final FakeRelayAction onPublish;
  final bool holdEose;
  final subscriptions = <(WebSocket, String)>[];
  final sockets = <WebSocket>[];
  final requests = <NostrEvent>[];
  final subscribed = Completer<void>();
  final published = Completer<void>();

  static Future<LocalFakeNwcRelay> start(FakeRelayAction onPublish,
      {bool holdEose = false}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final relay = LocalFakeNwcRelay._(server, onPublish, holdEose);
    server.listen((httpRequest) async {
      final socket = await WebSocketTransformer.upgrade(httpRequest);
      relay.sockets.add(socket);
      String? id;
      socket.listen((raw) async {
        try {
          final frame = jsonDecode(raw as String) as List<dynamic>;
          if (frame[0] == 'REQ') {
            id = frame[1] as String;
            relay.subscriptions.add((socket, id!));
            if (!relay.subscribed.isCompleted) relay.subscribed.complete();
            if (!holdEose) socket.add(jsonEncode(['EOSE', id]));
          } else if (frame[0] == 'EVENT' && id != null) {
            final request =
                NostrEvent.fromJsonVerified(frame[1] as Map<String, dynamic>);
            if (request == null) return;
            relay.requests.add(request);
            if (!relay.published.isCompleted) relay.published.complete();
            await relay.onPublish(socket, id!, request);
          }
        } catch (_) {
          // A malformed fake frame cannot cause a real wallet action.
        }
      }, onError: (Object _) {});
    });
    return relay;
  }

  void releaseEose() {
    for (final (socket, id) in subscriptions) {
      socket.add(jsonEncode(['EOSE', id]));
    }
  }

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }
}

Future<void> sendFakeResponse(
    WebSocket socket, String subscription, NostrEvent request,
    {String? preimage, String? eventId, String? signer}) async {
  final key = signer ?? testWalletSecret;
  final body = jsonEncode({
    'result_type': 'pay_invoice',
    'result': {'preimage': preimage ?? '55' * 32}
  });
  final cipher = await nip44.Nip44.encryptMessage(body, key, request.pubkey);
  final response = NostrEvent.sign(
    privateKeyHex: key,
    kind: kNwcResponseKind,
    content: cipher,
    tags: [
      ['p', request.pubkey],
      ['e', eventId ?? request.id],
    ],
  );
  socket.add(jsonEncode(['EVENT', subscription, response.toJson()]));
}

/// Test-only bridge from the fake fixture coordinator to real *experimental*
/// NWC/journal code and a loopback relay. No production caller uses this.
///
/// The fake coordinator's original gate is too early. An optional test hook can
/// also recheck fake fixture state at the NWC send boundary; it is not mandatory
/// for other NWC callers. The marker is synthetic: the real journal has NO
/// durable marker.
/// Explicit bridge cancellation forwards to the NWC control. Tests below must
/// not interpret this bridge as proof of current freshness, cross-process safety,
/// Tor routing, wallet settlement or permission to pay.
class LocalNwcBridge {
  LocalNwcBridge({
    required this.pipeline,
    required this.operations,
    required this.journal,
    required this.relay,
    this.timeout = const Duration(milliseconds: 350),
    this.holdBeforeReserve,
    this.useTransportGate = true,
  }) {
    operations.gates[FakeZapStep.reserve] = _PreparationGate(this);
    operations.gates[FakeZapStep.response] = _ResponseGate(this);
    operations.onFakePublication = () {
      if (!_release.isCompleted) _release.complete(true);
    };
  }

  final FakeFixturePipeline pipeline;
  final ReleasingFakeOperations operations;
  final ZapNwcAttemptJournal journal;
  final LocalFakeNwcRelay relay;
  final Duration timeout;
  final Completer<void>? holdBeforeReserve;
  final bool useTransportGate;
  int transportGateCalls = 0;
  final NwcPublicationControl control = NwcPublicationControl();
  final Completer<bool> _release = Completer<bool>();
  final reservationStarted = Completer<void>();
  final reservationSettled = Completer<void>();
  ZapNwcJournalResult? reservationResult;
  String? requestId;
  Future<NwcResponse?>? _transport;
  bool _started = false;

  /// Ensures errors in a late transport future are consumed even if the model
  /// is cancelled before its fake response gate starts.
  void _beginTransport(FakeZapGate reservationGate) {
    final evidence = pipeline.invoiceInspection;
    if (evidence == null) {
      reservationGate.result.complete(false);
      return;
    }
    // Only the URL of this locally bound server is ever passed to NWC.
    final connection = NwcConnection(
      walletPubkey: bip340.getPublicKey(testWalletSecret),
      relays: ['ws://127.0.0.1:${relay.server.port}'],
      secret: testClientSecret,
    );
    _transport = Future<NwcResponse?>.sync(
      () => sendNwcRequest(
        connection: connection,
        relayService: RelayService(),
        method: 'pay_invoice',
        params: {'invoice': pipeline.invoice},
        overallTimeout: timeout,
        publicationControl: control,
        relayRoute: NwcRelayRoute.loopbackForTesting(),
        beforePublicationAttempt: useTransportGate
            ? () {
                transportGateCalls++;
                final model = pipeline.coordinator.model;
                if (!model.check(revision: pipeline.revision)) return false;
                if (!pipeline.recheckForLoopbackTest()) return false;
                return model.check(revision: pipeline.revision);
              }
            : null,
        beforePublish: (id) async {
          requestId = id;
          if (!reservationStarted.isCompleted) reservationStarted.complete();
          try {
            if (holdBeforeReserve != null) await holdBeforeReserve!.future;
            reservationResult = await journal.reserve(
              network: evidence.network,
              paymentHash: evidence.paymentHash,
              walletPubkey: connection.walletPubkey,
              requestId: id,
            );
            final reserved = reservationResult == ZapNwcJournalResult.reserved;
            if (!reservationGate.result.isCompleted) {
              reservationGate.result.complete(reserved);
            }
            if (!reserved) return false;
            return await _release.future;
          } catch (_) {
            if (!reservationGate.result.isCompleted) {
              reservationGate.result.complete(false);
            }
            return false;
          } finally {
            // For held successful preparation this settles after release; for a
            // late cancellation it also makes the eventual journal write visible.
            if (!reservationSettled.isCompleted) reservationSettled.complete();
          }
        },
      ),
    ).then<NwcResponse?>((response) => response,
        onError: (Object _, StackTrace __) {
      if (!reservationGate.result.isCompleted) {
        reservationGate.result.complete(false);
      }
      return null;
    });
  }

  void cancel() {
    control.cancel();
    pipeline.coordinator.cancel();
  }

  Future<FakeZapResult> run() async {
    if (_started) return FakeZapResult.alreadyStarted;
    _started = true;
    try {
      return await pipeline.coordinator.run();
    } finally {
      control.cancel();
      if (!_release.isCompleted) _release.complete(false);
    }
  }
}

class ReleasingFakeOperations extends FakeZapOperations {
  void Function()? onFakePublication;
  @override
  void publish() {
    super.publish();
    onFakePublication?.call();
  }
}

class _PreparationGate extends FakeZapGate {
  _PreparationGate(this.bridge);
  final LocalNwcBridge bridge;
  @override
  Future<bool> start() {
    final future = super.start();
    bridge._beginTransport(this);
    return future;
  }

  @override
  void cancel() {
    super.cancel();
    bridge.control.cancel();
  }
}

class _ResponseGate extends FakeZapGate {
  _ResponseGate(this.bridge);
  final LocalNwcBridge bridge;
  @override
  Future<bool> start() {
    final future = super.start();
    final transport = bridge._transport;
    if (transport == null) {
      result.complete(false);
      return future;
    }
    transport.then((response) {
      final id = bridge.requestId;
      final hash = bridge.pipeline.invoiceInspection?.paymentHash;
      final matched = id != null &&
          hash != null &&
          inspectZapNwcResponse(
                  response: response,
                  expectedRequestId: id,
                  expectedPaymentHash: hash) ==
              ZapNwcResponseObservation.matchingPreimage;
      if (!result.isCompleted) result.complete(matched);
    }, onError: (Object _, StackTrace __) {
      if (!result.isCompleted) result.complete(false);
    });
    return future;
  }

  @override
  void cancel() {
    super.cancel();
    bridge.control.cancel();
  }
}
