// ignore_for_file: experimental_member_use
// Local-only NWC transport tests. The fake wallet does not pay invoices.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_guard.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_nwc_response_inspection.dart';
import 'package:molstr/core/payments/zap_outgoing_invoice_inspection.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;

// Hard-coded, disposable test keys only. Never use these with real funds.
const walletSecret =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const clientSecret =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const fakeInvoice = 'not-a-real-lightning-invoice';

typedef OnPublish = Future<void> Function(
    WebSocket socket, String subscriptionId, NostrEvent request);

class FakeRelay {
  FakeRelay._(
      this.server, this.onPublish, this.closeSubscription, this.holdEose);
  final HttpServer server;
  final OnPublish onPublish;
  final bool closeSubscription;
  final bool holdEose;
  final subscriptionReceived = Completer<void>();
  final requests = <NostrEvent>[];
  final sockets = <WebSocket>[];
  final published = Completer<void>();

  static Future<FakeRelay> start(OnPublish onPublish,
      {bool closeSubscription = false, bool holdEose = false}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final relay = FakeRelay._(server, onPublish, closeSubscription, holdEose);
    server.listen((httpRequest) async {
      final socket = await WebSocketTransformer.upgrade(httpRequest);
      relay.sockets.add(socket);
      String? subscriptionId;
      socket.listen((raw) async {
        final frame = jsonDecode(raw as String) as List<dynamic>;
        if (frame[0] == 'REQ') {
          subscriptionId = frame[1] as String;
          if (!relay.subscriptionReceived.isCompleted) {
            relay.subscriptionReceived.complete();
          }
          if (relay.closeSubscription) {
            socket.add(jsonEncode(['CLOSED', subscriptionId, 'test close']));
          } else if (!relay.holdEose) {
            socket.add(jsonEncode(['EOSE', subscriptionId]));
          }
        } else if (frame[0] == 'EVENT') {
          final request =
              NostrEvent.fromJsonVerified(frame[1] as Map<String, dynamic>);
          if (request == null || subscriptionId == null) return;
          relay.requests.add(request);
          if (!relay.published.isCompleted) relay.published.complete();
          await relay.onPublish(socket, subscriptionId!, request);
        }
      }, onError: (Object _) {});
    });
    return relay;
  }

  String get url => 'ws://127.0.0.1:${server.port}';

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }
}

Future<Map<String, dynamic>> makeResponse(NostrEvent request,
    {String? requestId,
    String signer = walletSecret,
    String resultType = 'pay_invoice',
    Map<String, dynamic>? result,
    Map<String, dynamic>? error}) async {
  final payload = <String, dynamic>{
    'result_type': resultType,
    if (result != null) 'result': result,
    if (error != null) 'error': error,
  };
  final ciphertext = await nip44.Nip44.encryptMessage(
      jsonEncode(payload), signer, request.pubkey);
  return NostrEvent.sign(
    privateKeyHex: signer,
    kind: kNwcResponseKind,
    content: ciphertext,
    tags: [
      ['p', request.pubkey],
      ['e', requestId ?? request.id],
    ],
  ).toJson();
}

void reply(WebSocket socket, String sub, Map<String, dynamic> event) {
  socket.add(jsonEncode(['EVENT', sub, event]));
}

NwcConnection connection(List<FakeRelay> relays) => NwcConnection(
      walletPubkey: bip340.getPublicKey(walletSecret),
      relays: relays.map((r) => r.url).toList(),
      secret: clientSecret,
    );

Future<NwcResponse?> sendFake(List<FakeRelay> relays,
        {Duration timeout = const Duration(seconds: 2),
        String invoice = fakeInvoice}) =>
    sendNwcRequest(
      connection: connection(relays),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: {'invoice': invoice},
      publicationControl: NwcPublicationControl(),
      beforePublish: (_) async => true,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      overallTimeout: timeout,
    );

void main() {
  test('fake wallet sees one encrypted request and returns its response',
      () async {
    late Map<String, dynamic> requestPayload;
    final relay = await FakeRelay.start((socket, sub, request) async {
      final plaintext = await nip44.Nip44.decryptMessage(
          request.content, walletSecret, request.pubkey);
      requestPayload = jsonDecode(plaintext) as Map<String, dynamic>;
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': '55' * 32}));
    });
    addTearDown(relay.close);
    final result = await sendFake([relay]);
    expect(relay.requests, hasLength(1));
    expect(requestPayload['method'], 'pay_invoice');
    expect(requestPayload['params'], {'invoice': fakeInvoice});
    expect(result?.success, isTrue);
    expect(result?.result['preimage'], '55' * 32);
    // This is a wallet response, not proof that any payment occurred.
  });

  test('test-only inspection then fake wallet; wrong amount is blocked',
      () async {
    const dir = 'test/fixtures/zap_validation';
    final invoice = File('$dir/invoice.txt').readAsStringSync().trim();
    final request = File('$dir/request.json').readAsStringSync();
    final now =
        DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);
    String? receivedInvoice;
    final relay = await FakeRelay.start((socket, sub, event) async {
      final plaintext = await nip44.Nip44.decryptMessage(
          event.content, walletSecret, event.pubkey);
      final payload = jsonDecode(plaintext) as Map<String, dynamic>;
      receivedInvoice = (payload['params'] as Map)['invoice'] as String;
      reply(socket, sub,
          await makeResponse(event, result: {'preimage': '55' * 32}));
    });
    addTearDown(relay.close);
    // Test-only wiring, NOT payment authorization or recipient authentication.
    Future<NwcResponse?> simulate(int amount) async {
      final inspection = inspectOutgoingZapInvoice(
        invoice: invoice,
        expectedMsats: amount,
        requestJson: request,
        expectedNetwork: ZapInvoiceNetwork.bitcoin,
        now: now,
      );
      if (inspection == null) return null;
      return sendFake([relay], invoice: invoice);
    }

    expect(await simulate(21001), isNull);
    expect(relay.requests, isEmpty);
    final response = await simulate(21000);
    expect(response?.success, isTrue);
    expect(receivedInvoice, invoice);
    expect(relay.requests, hasLength(1));
  });

  test('test-only guard blocks a concurrent attempt and timeout retry',
      () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final guard = ZapNwcAttemptGuard();
    const network = ZapInvoiceNetwork.bitcoin;
    const hash =
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
    Future<NwcResponse?> simulate() async {
      final reservation = guard.reserve(network: network, paymentHash: hash);
      if (reservation != ZapNwcAttemptReservation.reserved) return null;
      return sendFake([relay], timeout: const Duration(milliseconds: 500));
    }

    final pending = simulate();
    await relay.published.future.timeout(const Duration(seconds: 3));
    expect(await simulate(), isNull);
    expect(await pending, isNull);
    expect(await simulate(), isNull);
    expect(relay.requests, hasLength(1));
    // This proves nothing across a restart, other guard, or device.
  });

  test('test-only journal blocks concurrent and post-reopen timeout retries',
      () async {
    final dir = Directory.systemTemp.createTempSync('nwc-sim-journal-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/attempts.sqlite';
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    const hash =
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
    const continuityId =
        'a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0';
    final walletPubkey = bip340.getPublicKey(walletSecret);
    final store = ZapNwcAttemptJournal(path, continuityId: continuityId);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    // Test-only wiring: a journal reservation is NOT payment authorization.
    Future<NwcResponse?> simulate(String reqId) async {
      final status = await store.reserve(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: hash,
        walletPubkey: walletPubkey,
        requestId: reqId,
      );
      if (status != ZapNwcJournalResult.reserved) return null;
      return sendFake([relay], timeout: const Duration(milliseconds: 500));
    }

    final pending = simulate('11' * 32);
    await relay.published.future.timeout(const Duration(seconds: 3));
    expect(
        await ZapNwcAttemptJournal(path, continuityId: continuityId).reserve(
          network: ZapInvoiceNetwork.bitcoin,
          paymentHash: hash,
          walletPubkey: walletPubkey,
          requestId: '22' * 32,
        ),
        ZapNwcJournalResult.duplicate);
    expect(await pending, isNull);
    expect(
        await ZapNwcAttemptJournal(path, continuityId: continuityId).reserve(
          network: ZapInvoiceNetwork.bitcoin,
          paymentHash: hash,
          walletPubkey: 'ee' * 32,
          requestId: '33' * 32,
        ),
        ZapNwcJournalResult.duplicate);
    expect(relay.requests, hasLength(1));
    // This does not test a crash during publication, backup rollback,
    // other devices, or whether a wallet actually paid.
  });

  test('test-only fake wallet response is inspected against expected hash',
      () async {
    const hash =
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
    final relay = await FakeRelay.start((socket, sub, request) async {
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': '55' * 32}));
    });
    addTearDown(relay.close);
    final response = await sendFake([relay]);
    final observation = inspectZapNwcResponse(
      response: response,
      expectedRequestId: relay.requests.single.id,
      expectedPaymentHash: hash,
    );
    expect(observation, ZapNwcResponseObservation.matchingPreimage);
    expect(
        inspectZapNwcResponse(
          response: response,
          expectedRequestId: relay.requests.single.id,
          expectedPaymentHash: '00' * 32,
        ),
        ZapNwcResponseObservation.unknown);
    // Fake server returns a predetermined preimage: no payment happened.
  });

  test('prepared request id is recorded before a fake wallet sees it',
      () async {
    final dir = Directory.systemTemp.createTempSync('nwc-correlation-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/attempts.sqlite';
    const hash =
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
    const continuityId =
        'a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc1';
    final journal = ZapNwcAttemptJournal(path, continuityId: continuityId);
    expect(await journal.initializeNew(), ZapNwcJournalResult.created);
    String? persistedBeforeEvent;
    final relay = await FakeRelay.start((socket, sub, request) async {
      final found = await ZapNwcAttemptJournal(path, continuityId: continuityId)
          .lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: hash);
      expect(found.status, ZapNwcJournalLookupStatus.found);
      persistedBeforeEvent = found.requestId;
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': '55' * 32}));
    });
    addTearDown(relay.close);
    final conn = connection([relay]);
    final response = await sendNwcRequest(
      connection: conn,
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: NwcPublicationControl(),
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      beforePublish: (id) async =>
          await journal.reserve(
              network: ZapInvoiceNetwork.bitcoin,
              paymentHash: hash,
              walletPubkey: conn.walletPubkey,
              requestId: id) ==
          ZapNwcJournalResult.reserved,
    );
    expect(response?.requestId, persistedBeforeEvent);
    expect(persistedBeforeEvent, relay.requests.single.id);
    expect(
        inspectZapNwcResponse(
            response: response,
            expectedRequestId: persistedBeforeEvent!,
            expectedPaymentHash: hash),
        ZapNwcResponseObservation.matchingPreimage);
    final reopened =
        await ZapNwcAttemptJournal(path, continuityId: continuityId)
            .lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: hash);
    expect(reopened.walletPubkey, conn.walletPubkey);
    expect(reopened.requestId, persistedBeforeEvent);
    // Fake event only: none of this establishes that a real payment occurred.
  });

  test('failed preparation never connects and hides callback exception text',
      () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    Future<NwcResponse?> send(Future<bool> Function(String) before) =>
        sendNwcRequest(
          connection: connection([relay]),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': fakeInvoice},
          publicationControl: NwcPublicationControl(),
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute.loopbackForTesting(),
          beforePublish: before,
        );
    await expectLater(
        send((_) async => false), throwsA(isA<NwcRequestPreparationFailed>()));
    await expectLater(
        send((_) async => throw StateError('private sentinel')),
        throwsA(isA<NwcRequestPreparationFailed>().having(
            (e) => e.toString().contains('private sentinel'),
            'leaks text',
            false)));
    expect(relay.sockets, isEmpty);
    expect(relay.requests, isEmpty);
  });

  test('transport waits for preparation before opening relay sockets',
      () async {
    final relay = await FakeRelay.start((socket, sub, request) async {
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': '55' * 32}));
    });
    addTearDown(relay.close);
    final started = Completer<void>();
    final allow = Completer<bool>();
    final result = sendNwcRequest(
      connection: connection([relay]),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: NwcPublicationControl(),
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      beforePublish: (_) {
        started.complete();
        return allow.future;
      },
    );
    await started.future.timeout(const Duration(seconds: 2));
    expect(relay.sockets, isEmpty);
    allow.complete(true);
    expect((await result)?.success, isTrue);
    expect(relay.requests, hasLength(1));
  });

  test('pre-cancelled control never opens a socket and cannot be reused',
      () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final control = NwcPublicationControl()..cancel();
    Future<NwcResponse?> send() => sendNwcRequest(
          connection: connection([relay]),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': fakeInvoice},
          publicationControl: control,
          beforePublish: (_) async => true,
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute.loopbackForTesting(),
        );
    await expectLater(
        send(), throwsA(isA<NwcRequestCancelledBeforePublication>()));
    await expectLater(send(), throwsA(isA<StateError>()));
    expect(control.publicationAttempted, isFalse);
    expect(relay.sockets, isEmpty);
  });

  test('cancel during preparation fences late true and late journal commit',
      () async {
    final dir = Directory.systemTemp.createTempSync('nwc-cancel-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/attempts.sqlite';
    const continuityId =
        'a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc2';
    final journal = ZapNwcAttemptJournal(path, continuityId: continuityId);
    expect(await journal.initializeNew(), ZapNwcJournalResult.created);
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final conn = connection([relay]);
    final control = NwcPublicationControl();
    final started = Completer<void>();
    final release = Completer<void>();
    final callbackDone = Completer<void>();
    const hash =
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
    final pending = sendNwcRequest(
      connection: conn,
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: control,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      beforePublish: (id) async {
        started.complete();
        await release.future;
        try {
          expect(
              await journal.reserve(
                  network: ZapInvoiceNetwork.bitcoin,
                  paymentHash: hash,
                  walletPubkey: conn.walletPubkey,
                  requestId: id),
              ZapNwcJournalResult.reserved);
          return true;
        } finally {
          callbackDone.complete();
        }
      },
    );
    final outcome = expectLater(
        pending, throwsA(isA<NwcRequestCancelledBeforePublication>()));
    await started.future.timeout(const Duration(seconds: 2));
    control.cancel();
    await outcome;
    expect(control.publicationAttempted, isFalse);
    release.complete();
    await callbackDone.future.timeout(const Duration(seconds: 3));
    expect(relay.sockets, isEmpty);
    expect(relay.requests, isEmpty);
    expect(
        (await ZapNwcAttemptJournal(path, continuityId: continuityId)
                .lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: hash))
            .status,
        ZapNwcJournalLookupStatus.found);
    // Cancel stops transport publication, not the already-running callback.
  });

  test('cancel during connection setup prevents publication', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final received = Completer<void>();
    server.listen((_) {
      if (!received.isCompleted) received.complete();
      // Deliberately never answer the WebSocket upgrade.
    });
    final control = NwcPublicationControl();
    final pending = sendNwcRequest(
      connection: NwcConnection(
        walletPubkey: bip340.getPublicKey(walletSecret),
        relays: ['ws://127.0.0.1:${server.port}'],
        secret: clientSecret,
      ),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: control,
      beforePublish: (_) async => true,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
    );
    final outcome = expectLater(
        pending, throwsA(isA<NwcRequestCancelledBeforePublication>()));
    await received.future.timeout(const Duration(seconds: 3));
    control.cancel();
    await outcome.timeout(const Duration(seconds: 3));
    expect(control.publicationAttempted, isFalse);
  });

  test('cancel during subscription prevents publishing and relay fallback',
      () async {
    final first = await FakeRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(first.close);
    final second = await FakeRelay.start((_, __, ___) async {});
    addTearDown(second.close);
    final control = NwcPublicationControl();
    final pending = sendNwcRequest(
      connection: connection([first, second]),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: control,
      beforePublish: (_) async => true,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
    );
    final outcome = expectLater(
        pending, throwsA(isA<NwcRequestCancelledBeforePublication>()));
    await first.subscriptionReceived.future.timeout(const Duration(seconds: 3));
    control.cancel();
    await outcome.timeout(const Duration(seconds: 3));
    expect(control.publicationAttempted, isFalse);
    expect(first.requests, isEmpty);
    expect(second.sockets, isEmpty);
  });

  test('cancel after publication returns unknown and never tries next relay',
      () async {
    final first = await FakeRelay.start((_, __, ___) async {});
    addTearDown(first.close);
    final second = await FakeRelay.start((_, __, ___) async {});
    addTearDown(second.close);
    final control = NwcPublicationControl();
    final pending = sendNwcRequest(
      connection: connection([first, second]),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: control,
      beforePublish: (_) async => true,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      overallTimeout: const Duration(seconds: 10),
    );
    await first.published.future.timeout(const Duration(seconds: 3));
    expect(control.publicationAttempted, isTrue);
    control.cancel();
    expect(await pending.timeout(const Duration(seconds: 3)), isNull);
    expect(first.requests, hasLength(1));
    expect(second.sockets, isEmpty);
    // A real wallet may already have paid. Never treat null as failure.
  });

  test('one control cannot be shared by concurrent requests', () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final control = NwcPublicationControl();
    final started = Completer<void>();
    final release = Completer<bool>();
    Future<NwcResponse?> send() => sendNwcRequest(
          connection: connection([relay]),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': fakeInvoice},
          publicationControl: control,
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute.loopbackForTesting(),
          beforePublish: (_) {
            if (!started.isCompleted) started.complete();
            return release.future;
          },
        );
    final first = send();
    final outcome = expectLater(
        first, throwsA(isA<NwcRequestCancelledBeforePublication>()));
    await started.future.timeout(const Duration(seconds: 2));
    await expectLater(send(), throwsA(isA<StateError>()));
    control.cancel();
    await outcome;
    release.complete(true);
    expect(relay.sockets, isEmpty);
  });

  test('explicit cancel after an outer timeout prevents a late publication',
      () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final control = NwcPublicationControl();
    final started = Completer<void>();
    final release = Completer<bool>();
    final pending = sendNwcRequest(
      connection: connection([relay]),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: control,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      beforePublish: (_) {
        started.complete();
        return release.future;
      },
    );
    await started.future.timeout(const Duration(seconds: 2));
    await expectLater(pending.timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()));
    final cancelled = expectLater(
        pending, throwsA(isA<NwcRequestCancelledBeforePublication>()));
    control.cancel();
    await cancelled;
    release.complete(true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(control.publicationAttempted, isFalse);
    expect(relay.sockets, isEmpty);
  });

  test('late preparation error after cancel does not leak or publish',
      () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final control = NwcPublicationControl();
    final started = Completer<void>();
    final release = Completer<void>();
    final callbackFinished = Completer<void>();
    final pending = sendNwcRequest(
      connection: connection([relay]),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: control,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      beforePublish: (_) async {
        started.complete();
        await release.future;
        callbackFinished.complete();
        throw StateError('private late callback failure');
      },
    );
    final outcome = expectLater(
        pending, throwsA(isA<NwcRequestCancelledBeforePublication>()));
    await started.future.timeout(const Duration(seconds: 2));
    control.cancel();
    await outcome;
    release.complete();
    await callbackFinished.future.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(control.publicationAttempted, isFalse);
    expect(relay.sockets, isEmpty);
  });

  test('outer timeout does not cancel a delayed preparation', () async {
    final relay = await FakeRelay.start((socket, sub, request) async {
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': '55' * 32}));
    });
    addTearDown(relay.close);
    final started = Completer<void>();
    final allow = Completer<bool>();
    final operation = sendNwcRequest(
      connection: connection([relay]),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: NwcPublicationControl(),
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      beforePublish: (_) {
        started.complete();
        return allow.future;
      },
    );
    await started.future.timeout(const Duration(seconds: 2));
    await expectLater(operation.timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()));
    expect(relay.sockets, isEmpty);
    // A caller-side Future.timeout does not cancel the underlying operation.
    // This deliberately documents an unresolved payment integration hazard.
    allow.complete(true);
    expect((await operation)?.success, isTrue);
    expect(relay.requests, hasLength(1));
  });

  test('uncertain callback after commit never publishes or allows new request',
      () async {
    final dir = Directory.systemTemp.createTempSync('nwc-correlation-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/attempts.sqlite';
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    const hash =
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
    const continuityId =
        'a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc3';
    final journal = ZapNwcAttemptJournal(path, continuityId: continuityId);
    expect(await journal.initializeNew(), ZapNwcJournalResult.created);
    final conn = connection([relay]);
    await expectLater(
      sendNwcRequest(
        connection: conn,
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': fakeInvoice},
        publicationControl: NwcPublicationControl(),
        beforePublicationAttempt: () => true,
        relayRoute: NwcRelayRoute.loopbackForTesting(),
        beforePublish: (id) async {
          expect(
              await journal.reserve(
                  network: ZapInvoiceNetwork.bitcoin,
                  paymentHash: hash,
                  walletPubkey: conn.walletPubkey,
                  requestId: id),
              ZapNwcJournalResult.reserved);
          throw StateError('simulate failure after commit');
        },
      ),
      throwsA(isA<NwcRequestPreparationFailed>()),
    );
    expect(relay.sockets, isEmpty);
    final reopened = ZapNwcAttemptJournal(path, continuityId: continuityId);
    expect(
        (await reopened.lookup(
                network: ZapInvoiceNetwork.bitcoin, paymentHash: hash))
            .status,
        ZapNwcJournalLookupStatus.found);
    expect(
        await reopened.reserve(
            network: ZapInvoiceNetwork.bitcoin,
            paymentHash: hash,
            walletPubkey: conn.walletPubkey,
            requestId: '12' * 32),
        ZapNwcJournalResult.duplicate);
    // Even though this controlled test sent nothing, general crash recovery
    // cannot infer whether an external publish occurred. Never auto-retry.
  });

  test('ignores invalid signature, foreign wallet, wrong id and method',
      () async {
    final relay = await FakeRelay.start((socket, sub, request) async {
      final forged = await makeResponse(request, result: {'marker': 'forged'});
      forged['sig'] = '0' * 128;
      reply(socket, sub, forged);
      reply(
          socket,
          sub,
          await makeResponse(request,
              signer: 'cc' * 32, result: {'marker': 'foreign'}));
      reply(
          socket,
          sub,
          await makeResponse(request,
              requestId: '11' * 32, result: {'marker': 'wrong id'}));
      reply(
          socket,
          sub,
          await makeResponse(request,
              resultType: 'get_info', result: {'marker': 'wrong method'}));
      reply(socket, sub,
          await makeResponse(request, result: {'marker': 'valid'}));
    });
    addTearDown(relay.close);
    final result = await sendFake([relay]);
    expect(result?.result['marker'], 'valid');
    expect(relay.requests, hasLength(1));
  });

  test('silence produces unknown status without an automatic retry', () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final result =
        await sendFake([relay], timeout: const Duration(milliseconds: 300));
    expect(result, isNull);
    expect(relay.requests, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(relay.requests, hasLength(1));
    // Nothing here proves that a real wallet did or did not pay.
  });

  test('a late response attempt cannot turn timeout into success', () async {
    final allowReply = Completer<void>();
    final handled = Completer<void>();
    final relay = await FakeRelay.start((socket, sub, request) async {
      await allowReply.future;
      try {
        reply(socket, sub,
            await makeResponse(request, result: {'preimage': '55' * 32}));
      } catch (_) {
        // The request has already closed the socket after timing out.
      } finally {
        handled.complete();
      }
    });
    addTearDown(relay.close);
    final response =
        await sendFake([relay], timeout: const Duration(milliseconds: 300));
    expect(response, isNull);
    allowReply.complete();
    await handled.future.timeout(const Duration(seconds: 3));
    expect(response, isNull);
    expect(relay.requests, hasLength(1));
    // Checking the wallet independently is still required.
  });

  test('separate concurrent calls are not deduplicated by the transport',
      () async {
    final relay = await FakeRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final results = await Future.wait([
      sendFake([relay], timeout: const Duration(milliseconds: 300)),
      sendFake([relay], timeout: const Duration(milliseconds: 300)),
    ]);
    expect(results, [null, null]);
    expect(relay.requests, hasLength(2));
    expect(relay.requests[0].id, isNot(relay.requests[1].id));
    // A future coordinator must prevent duplicate submissions.
  });

  test('wallet error is returned, with no automatic retry', () async {
    final relay = await FakeRelay.start((socket, sub, request) async {
      reply(
          socket,
          sub,
          await makeResponse(request,
              error: {'code': 'INSUFFICIENT_BALANCE', 'message': 'test'}));
    });
    addTearDown(relay.close);
    final result = await sendFake([relay]);
    expect(result?.success, isFalse);
    expect(result?.errorCode, 'INSUFFICIENT_BALANCE');
    expect(relay.requests, hasLength(1));
  });

  test('payment is not sent to a second relay after a silent publication',
      () async {
    final first = await FakeRelay.start((_, __, ___) async {});
    addTearDown(first.close);
    final second = await FakeRelay.start((_, __, ___) async {});
    addTearDown(second.close);
    final result = await sendFake([first, second],
        timeout: const Duration(milliseconds: 300));
    expect(result, isNull); // Unknown, not failure.
    expect(first.requests, hasLength(1));
    expect(second.requests, isEmpty);
    expect(second.sockets, isEmpty);
  });

  test('payment may use another relay only before publication', () async {
    final first =
        await FakeRelay.start((_, __, ___) async {}, closeSubscription: true);
    addTearDown(first.close);
    final second = await FakeRelay.start((socket, sub, request) async {
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': '55' * 32}));
    });
    addTearDown(second.close);
    final result = await sendFake([first, second]);
    expect(first.requests, isEmpty);
    expect(second.requests, hasLength(1));
    expect(result?.success, isTrue);
  });

  test('connection failure before publication can use another relay', () async {
    final first = await FakeRelay.start((_, __, ___) async {});
    final unusedUrl = first.url;
    await first.close();
    final second = await FakeRelay.start((socket, sub, request) async {
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': '55' * 32}));
    });
    addTearDown(second.close);
    final result = await sendNwcRequest(
      connection: NwcConnection(
        walletPubkey: bip340.getPublicKey(walletSecret),
        relays: [unusedUrl, second.url],
        secret: clientSecret,
      ),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: const {'invoice': fakeInvoice},
      publicationControl: NwcPublicationControl(),
      beforePublish: (_) async => true,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      overallTimeout: const Duration(seconds: 2),
    );
    expect(result?.success, isTrue);
    expect(second.requests, hasLength(1));
  });

  test('disconnect after publication does not trigger another relay', () async {
    final first = await FakeRelay.start((socket, _, __) async {
      await socket.close();
    });
    addTearDown(first.close);
    final second = await FakeRelay.start((_, __, ___) async {});
    addTearDown(second.close);
    final result = await sendFake([first, second],
        timeout: const Duration(milliseconds: 300));
    expect(result, isNull);
    expect(first.requests, hasLength(1));
    expect(second.requests, isEmpty);
    expect(second.sockets, isEmpty);
  });

  test('all subscriptions closed causes no publication', () async {
    final first =
        await FakeRelay.start((_, __, ___) async {}, closeSubscription: true);
    addTearDown(first.close);
    final second =
        await FakeRelay.start((_, __, ___) async {}, closeSubscription: true);
    addTearDown(second.close);
    await expectLater(
        sendFake([first, second]),
        throwsA(isA<NwcRequestUnavailable>().having((e) => e.problem, 'problem',
            NwcRequestProblem.subscriptionClosed)));
    expect(first.requests, isEmpty);
    expect(second.requests, isEmpty);
  });

  test('read-only get_info retains multi-relay publication', () async {
    final first = await FakeRelay.start((_, __, ___) async {});
    addTearDown(first.close);
    final second = await FakeRelay.start((_, __, ___) async {});
    addTearDown(second.close);
    final result = await sendNwcRequest(
      connection: connection([first, second]),
      relayService: RelayService(),
      method: 'get_info',
      overallTimeout: const Duration(milliseconds: 300),
    );
    expect(result, isNull);
    expect(first.requests, hasLength(1));
    expect(second.requests, hasLength(1));
    expect(first.requests.single.id, second.requests.single.id);
  });

  test('transport success flag does not validate the returned preimage',
      () async {
    final relay = await FakeRelay.start((socket, sub, request) async {
      reply(socket, sub,
          await makeResponse(request, result: {'preimage': 'not-a-preimage'}));
    });
    addTearDown(relay.close);
    final result = await sendFake([relay]);
    // Documents the current transport contract and a future integration gap.
    expect(result?.success, isTrue);
    expect(result?.result['preimage'], 'not-a-preimage');
  });
}
