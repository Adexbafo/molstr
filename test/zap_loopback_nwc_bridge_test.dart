// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:sqlite3/sqlite3.dart';

import 'support/zap_fake_async_coordinator.dart';
import 'support/zap_fake_fixture_pipeline.dart';
import 'support/zap_loopback_nwc_bridge.dart';

const dir = 'test/fixtures/zap_validation';
const sender =
    '2c0b7cf95324a07d05398b240174dc0c2be444d96b159aa6c7f7b1e668680991';
String fixture(String name) => File('$dir/$name').readAsStringSync();
NostrEvent event(String name) => NostrEvent.fromJsonVerified(
    jsonDecode(fixture(name)) as Map<String, dynamic>)!;

void main() {
  final note = event('target.json');
  final request = event('request.json');
  final invoice = fixture('invoice.txt').trim();
  final now =
      DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);
  final profile = NostrEvent.sign(
    privateKeyHex: '11' * 32,
    kind: 0,
    createdAt: 1700000001,
    content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
  );
  const continuityId =
      'c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0';
  late Directory temp;
  late ZapNwcAttemptJournal journal;
  setUp(() async {
    temp = Directory.systemTemp.createTempSync('zap-loopback-');
    journal = ZapNwcAttemptJournal(
      '${temp.path}/attempts.sqlite',
      continuityId: continuityId,
    );
    expect(await journal.initializeNew(), ZapNwcJournalResult.created);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  LocalNwcBridge bridge(LocalFakeNwcRelay relay,
      {Completer<void>? holdBeforeReserve,
      ZapNwcAttemptJournal? journalOverride,
      NostrEvent? zap,
      bool useTransportGate = true}) {
    final ops = ReleasingFakeOperations();
    final pipeline = FakeFixturePipeline(
      target: note,
      profile: profile,
      request: zap ?? request,
      expectedSender: sender,
      invoice: invoice,
      requestTime: now,
      invoiceTime: now,
      fakeOperations: ops,
    );
    return LocalNwcBridge(
      pipeline: pipeline,
      operations: ops,
      journal: journalOverride ?? journal,
      relay: relay,
      holdBeforeReserve: holdBeforeReserve,
      useTransportGate: useTransportGate,
    );
  }

  test('real journal stores signed request id before loopback relay sees event',
      () async {
    String? observedInvoice;
    String? persistedId;
    late LocalNwcBridge b;
    final relay = await LocalFakeNwcRelay.start((socket, sub, event) async {
      final raw = await nip44.Nip44.decryptMessage(
          event.content, testWalletSecret, event.pubkey);
      final payload = jsonDecode(raw) as Map<String, dynamic>;
      observedInvoice = (payload['params'] as Map)['invoice'] as String;
      final inspection = await journal.lookup(
          network: b.pipeline.invoiceInspection!.network,
          paymentHash: b.pipeline.invoiceInspection!.paymentHash);
      persistedId = inspection.requestId;
      await sendFakeResponse(socket, sub, event);
    });
    addTearDown(relay.close);
    b = bridge(relay);
    expect(await b.run(), FakeZapResult.matchingObservation);
    expect(b.reservationResult, ZapNwcJournalResult.reserved);
    expect(b.transportGateCalls, 1);
    expect(b.pipeline.boundaryChecks, 2); // model gate, then transport gate
    expect(relay.requests, hasLength(1));
    expect(persistedId, relay.requests.single.id);
    expect(observedInvoice, invoice);
    // Matching fixture preimage from a signed disposable test key: no payment.
  });

  test('wrong wallet and request responses are ignored before valid response',
      () async {
    final relay = await LocalFakeNwcRelay.start((socket, sub, event) async {
      await sendFakeResponse(socket, sub, event, signer: 'cc' * 32);
      await sendFakeResponse(socket, sub, event, eventId: '34' * 32);
      await sendFakeResponse(socket, sub, event);
    });
    addTearDown(relay.close);
    final b = bridge(relay);
    expect(await b.run(), FakeZapResult.matchingObservation);
    expect(relay.requests, hasLength(1));
  });

  test('duplicate start does not cancel the in-flight loopback request',
      () async {
    final relay = await LocalFakeNwcRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final b = bridge(relay);
    final first = b.run();
    await relay.published.future.timeout(const Duration(seconds: 3));
    expect(await b.run(), FakeZapResult.alreadyStarted);
    expect(b.control.isCancelled, isFalse);
    b.cancel();
    expect(await first, FakeZapResult.unknown);
    expect(relay.requests, hasLength(1));
  });

  test('wrong fake wallet preimage is unknown and no automatic retry occurs',
      () async {
    final relay = await LocalFakeNwcRelay.start((socket, sub, event) async {
      await sendFakeResponse(socket, sub, event, preimage: '66' * 32);
    });
    addTearDown(relay.close);
    final b = bridge(relay);
    expect(await b.run(), FakeZapResult.unknown);
    expect(relay.requests, hasLength(1));
    expect(await b.run(), FakeZapResult.alreadyStarted);
    expect(relay.requests, hasLength(1));
  });

  test('silence remains unknown; reopened journal blocks another fake attempt',
      () async {
    final relay = await LocalFakeNwcRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final first = bridge(relay);
    expect(await first.run(), FakeZapResult.unknown);
    expect(relay.requests, hasLength(1));
    final before = relay.sockets.length;
    final second = bridge(
      relay,
      journalOverride:
          ZapNwcAttemptJournal(journal.path, continuityId: continuityId),
    );
    expect(await second.run(), FakeZapResult.stopped);
    expect(second.reservationResult, ZapNwcJournalResult.duplicate);
    expect(relay.requests, hasLength(1));
    expect(relay.sockets.length, before);
  });

  test('SQLite busy prevents fake coordinator from opening relay socket',
      () async {
    final relay = await LocalFakeNwcRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final db = zapSqlite.open(journal.path, mode: OpenMode.readWrite);
    db.execute('BEGIN IMMEDIATE');
    try {
      final b = bridge(relay);
      expect(await b.run(), FakeZapResult.stopped);
      expect(b.reservationResult, ZapNwcJournalResult.busy);
      expect(relay.sockets, isEmpty);
      expect(relay.requests, isEmpty);
    } finally {
      db.execute('ROLLBACK');
      db.dispose();
    }
  });

  test('cancel before late journal commit prevents any relay socket', () async {
    final release = Completer<void>();
    final relay = await LocalFakeNwcRelay.start((_, __, ___) async {});
    addTearDown(relay.close);
    final b = bridge(relay, holdBeforeReserve: release);
    final running = b.run();
    await b.reservationStarted.future.timeout(const Duration(seconds: 3));
    b.cancel();
    expect(await running, FakeZapResult.stopped);
    release.complete();
    await b.reservationSettled.future.timeout(const Duration(seconds: 3));
    expect(b.reservationResult, ZapNwcJournalResult.reserved);
    expect(relay.sockets, isEmpty);
    expect(relay.requests, isEmpty);
    final evidence = b.pipeline.invoiceInspection!;
    final lookup = await journal.lookup(
        network: evidence.network, paymentHash: evidence.paymentHash);
    expect(lookup.requestId, b.requestId);
  });

  test('explicit cancel while EOSE is held prevents real loopback publish',
      () async {
    final relay =
        await LocalFakeNwcRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(relay.close);
    final b = bridge(relay);
    final running = b.run();
    await relay.subscribed.future.timeout(const Duration(seconds: 3));
    b.cancel();
    expect(await running, FakeZapResult.unknown);
    expect(b.transportGateCalls, 0);
    expect(b.control.publicationAttempted, isFalse);
    expect(relay.requests, isEmpty);
  });

  test('omitting mandatory transport gate stops before reservation or socket',
      () async {
    final relay = await LocalFakeNwcRelay.start((socket, sub, event) async {
      await sendFakeResponse(socket, sub, event);
    }, holdEose: true);
    addTearDown(relay.close);
    final b = bridge(relay, useTransportGate: false);
    expect(await b.run(), FakeZapResult.stopped);
    expect(b.reservationStarted.isCompleted, isFalse);
    expect(b.control.publicationAttempted, isFalse);
    expect(relay.sockets, isEmpty);
    expect(relay.requests, isEmpty);
  });

  test('changed context after subscription is rejected by transport gate',
      () async {
    final relay =
        await LocalFakeNwcRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(relay.close);
    final b = bridge(relay);
    final running = b.run();
    await relay.subscribed.future.timeout(const Duration(seconds: 3));
    b.pipeline.revision++;
    relay.releaseEose();
    expect(await running, FakeZapResult.unknown);
    expect(b.transportGateCalls, 1);
    expect(b.control.publicationAttempted, isFalse);
    expect(relay.requests, isEmpty);
  });

  test('invoice expiry after subscription is rejected by transport gate',
      () async {
    final relay =
        await LocalFakeNwcRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(relay.close);
    final b = bridge(relay);
    final running = b.run();
    await relay.subscribed.future.timeout(const Duration(seconds: 3));
    b.pipeline.invoiceTime = now.add(const Duration(hours: 2));
    relay.releaseEose();
    expect(await running, FakeZapResult.unknown);
    expect(b.transportGateCalls, 1);
    expect(b.pipeline.invoiceFreshAtBoundary, isFalse);
    expect(b.control.publicationAttempted, isFalse);
    expect(relay.requests, isEmpty);
  });

  test('gate rejection keeps the real reservation and does not retry',
      () async {
    final relay =
        await LocalFakeNwcRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(relay.close);
    final first = bridge(relay);
    final running = first.run();
    await relay.subscribed.future.timeout(const Duration(seconds: 3));
    first.pipeline.invoiceTime = now.add(const Duration(hours: 2));
    relay.releaseEose();
    expect(await running, FakeZapResult.unknown);
    expect(first.control.publicationAttempted, isFalse);
    final evidence = first.pipeline.invoiceInspection!;
    final retained = await journal.lookup(
        network: evidence.network, paymentHash: evidence.paymentHash);
    expect(retained.status, ZapNwcJournalLookupStatus.found);
    expect(retained.requestId, first.requestId);
    final socketsBefore = relay.sockets.length;
    final second = bridge(
      relay,
      journalOverride:
          ZapNwcAttemptJournal(journal.path, continuityId: continuityId),
    );
    expect(await second.run(), FakeZapResult.stopped);
    expect(second.reservationResult, ZapNwcJournalResult.duplicate);
    expect(relay.sockets.length, socketsBefore);
    expect(relay.requests, isEmpty);
  });

  test('clock rollback after subscription is rejected by transport gate',
      () async {
    final relay =
        await LocalFakeNwcRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(relay.close);
    final b = bridge(relay);
    final running = b.run();
    await relay.subscribed.future.timeout(const Duration(seconds: 3));
    b.pipeline.invoiceTime = now.subtract(const Duration(seconds: 1));
    relay.releaseEose();
    expect(await running, FakeZapResult.unknown);
    expect(b.transportGateCalls, 1);
    expect(b.control.publicationAttempted, isFalse);
    expect(relay.requests, isEmpty);
  });

  test('mutated signed request after subscription is rejected', () async {
    final mutable = NostrEvent.fromJsonVerified(request.toJson())!;
    final relay =
        await LocalFakeNwcRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(relay.close);
    final b = bridge(relay, zap: mutable);
    final running = b.run();
    await relay.subscribed.future.timeout(const Duration(seconds: 3));
    mutable.tags.first[1] = '00' * 32;
    relay.releaseEose();
    expect(await running, FakeZapResult.unknown);
    expect(b.pipeline.requestFreshAtBoundary, isFalse);
    expect(b.control.publicationAttempted, isFalse);
    expect(relay.requests, isEmpty);
  });

  test('stale request after subscription is rejected even for current invoice',
      () async {
    final relay =
        await LocalFakeNwcRelay.start((_, __, ___) async {}, holdEose: true);
    addTearDown(relay.close);
    final b = bridge(relay);
    final running = b.run();
    await relay.subscribed.future.timeout(const Duration(seconds: 3));
    b.pipeline.invoiceTime = now.add(const Duration(seconds: 502));
    relay.releaseEose();
    expect(await running, FakeZapResult.unknown);
    expect(b.pipeline.invoiceFreshAtBoundary, isTrue);
    expect(b.pipeline.requestFreshAtBoundary, isFalse);
    expect(b.control.publicationAttempted, isFalse);
    expect(relay.requests, isEmpty);
  });

  for (final throwGate in [false, true]) {
    test('gate $throwGate rejection does not publish or fall back', () async {
      final first = await LocalFakeNwcRelay.start((_, __, ___) async {});
      final second = await LocalFakeNwcRelay.start((_, __, ___) async {});
      addTearDown(first.close);
      addTearDown(second.close);
      final control = NwcPublicationControl();
      var calls = 0;
      final connection = NwcConnection(
        walletPubkey: bip340.getPublicKey(testWalletSecret),
        relays: [
          'ws://127.0.0.1:${first.server.port}',
          'ws://127.0.0.1:${second.server.port}'
        ],
        secret: testClientSecret,
      );
      await expectLater(
        sendNwcRequest(
          connection: connection,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'test-only'},
          publicationControl: control,
          beforePublish: (_) async => true,
          relayRoute: NwcRelayRoute.loopbackForTesting(),
          beforePublicationAttempt: () {
            calls++;
            if (throwGate) throw StateError('private sentinel');
            return false;
          },
        ),
        throwsA(isA<NwcPublicationGateRejected>().having(
            (e) => e.toString().contains('private sentinel'),
            'leaks text',
            false)),
      );
      expect(calls, 1);
      expect(control.publicationAttempted, isFalse);
      expect(first.requests, isEmpty);
      expect(second.sockets, isEmpty);
      expect(second.requests, isEmpty);
    });
  }

  test('cancellation during synchronous gate prevents publish and fallback',
      () async {
    final first = await LocalFakeNwcRelay.start((_, __, ___) async {});
    final second = await LocalFakeNwcRelay.start((_, __, ___) async {});
    addTearDown(first.close);
    addTearDown(second.close);
    final control = NwcPublicationControl();
    await expectLater(
      sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: bip340.getPublicKey(testWalletSecret),
          relays: [
            'ws://127.0.0.1:${first.server.port}',
            'ws://127.0.0.1:${second.server.port}'
          ],
          secret: testClientSecret,
        ),
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'test-only'},
        publicationControl: control,
        beforePublish: (_) async => true,
        relayRoute: NwcRelayRoute.loopbackForTesting(),
        beforePublicationAttempt: () {
          control.cancel();
          return true;
        },
      ),
      throwsA(isA<NwcRequestCancelledBeforePublication>()),
    );
    expect(control.publicationAttempted, isFalse);
    expect(first.requests, isEmpty);
    expect(second.sockets, isEmpty);
  });

  test('payment publication gate cannot accidentally apply to read-only calls',
      () async {
    await expectLater(
      sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: bip340.getPublicKey(testWalletSecret),
          relays: const ['ws://127.0.0.1:1'],
          secret: testClientSecret,
        ),
        relayService: RelayService(),
        method: 'get_info',
        beforePublicationAttempt: () => true,
      ),
      throwsArgumentError,
    );
    await expectLater(
      sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: bip340.getPublicKey(testWalletSecret),
          relays: const ['ws://127.0.0.1:1'],
          secret: testClientSecret,
        ),
        relayService: RelayService(),
        method: 'get_balance',
        beforePublish: (_) async => true,
      ),
      throwsArgumentError,
    );
  });
}
