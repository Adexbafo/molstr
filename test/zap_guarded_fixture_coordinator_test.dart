// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:sqlite3/sqlite3.dart';

import 'support/zap_guarded_fixture_coordinator.dart';
import 'support/zap_loopback_nwc_bridge.dart';
import 'support/zap_recovery_observation.dart';

const _dir = 'test/fixtures/zap_validation';
const _sender =
    '2c0b7cf95324a07d05398b240174dc0c2be444d96b159aa6c7f7b1e668680991';
const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';

String _fixture(String name) => File('$_dir/$name').readAsStringSync();

NostrEvent _event(String name) => NostrEvent.fromJsonVerified(
      jsonDecode(_fixture(name)) as Map<String, dynamic>,
    )!;

String _provider({
  String callback = 'https://zaptest.example.org/callback',
  String extra = '',
}) =>
    jsonEncode({
      'callback': callback,
      'minSendable': 1000,
      'maxSendable': 1000000,
      'metadata': extra.isEmpty ? '[]' : extra,
      'allowsNostr': true,
      'nostrPubkey': 'ab' * 32,
    });

Future<void> _sendCustomNwcReply(
  WebSocket socket,
  String subscription, {
  required String clientPubkey,
  required String taggedRequestId,
  required Map<String, dynamic> payload,
  String? rawCipherOverride,
  String signer = testWalletSecret,
}) async {
  final cipher = rawCipherOverride ??
      await nip44.Nip44.encryptMessage(
        jsonEncode(payload),
        signer,
        clientPubkey,
      );
  final response = NostrEvent.sign(
    privateKeyHex: signer,
    kind: kNwcResponseKind,
    content: cipher,
    tags: [
      ['p', clientPubkey],
      ['e', taggedRequestId],
    ],
  );
  socket.add(jsonEncode(['EVENT', subscription, response.toJson()]));
}

Future<void> _waitReleased(GuardedFixtureOwner owner) async {
  for (var i = 0; i < 100 && owner.active != 0; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(owner.active, 0);
}

void main() {
  final note = _event('target.json');
  final request = _event('request.json');
  final invoice = _fixture('invoice.txt').trim();
  final now = DateTime.fromMillisecondsSinceEpoch(
    1700000100 * 1000,
    isUtc: true,
  );
  final profile = NostrEvent.sign(
    privateKeyHex: '11' * 32,
    kind: 0,
    createdAt: 1700000001,
    content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
  );

  const continuityId =
      'd1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0';
  late Directory temp;
  late ZapNwcAttemptJournal journal;
  late GuardedFixtureContext context;
  late GuardedFixtureOwner owner;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('zap-guarded-fixture-');
    journal = ZapNwcAttemptJournal(
      '${temp.path}/journal.sqlite',
      continuityId: continuityId,
    );
    expect(await journal.initializeNew(), ZapNwcJournalResult.created);
    context = GuardedFixtureContext(
      sender: _sender,
      profileId: profile.id,
      wallTime: now,
    );
    owner = GuardedFixtureOwner();
  });

  tearDown(() => temp.deleteSync(recursive: true));

  GuardedFakeProvider fakeProvider({
    String? profileId,
    int? routingRevision,
    String? invoiceOverride,
    String? bodyOverride,
    int callbackStatusCode = 200,
    String? callbackBodyOverride,
    String? sentRequestOverride,
    Future<void>? providerHold,
    Future<void>? callbackHold,
  }) =>
      GuardedFakeProvider(
        profileId: profileId ?? profile.id,
        routingRevision: routingRevision ?? context.routingRevision,
        invoice: invoiceOverride ?? invoice,
        providerBody: bodyOverride ?? _provider(),
        callbackStatusCode: callbackStatusCode,
        callbackBodyOverride: callbackBodyOverride,
        sentRequestOverride: sentRequestOverride,
        providerHold: providerHold,
        callbackHold: callbackHold,
      );

  GuardedFixtureInput input(
    LocalFakeNwcRelay? relay, {
    int? loopbackPort,
    GuardedFakeProvider? provider,
    int amount = 21000,
    ZapInvoiceNetwork network = ZapInvoiceNetwork.bitcoin,
    ZapNwcAttemptJournal? journalOverride,
    Duration timeout = const Duration(seconds: 5),
    Duration responseTimeout = const Duration(milliseconds: 350),
    Future<void>? holdBeforeReserve,
    Future<void>? holdAfterReserve,
    NostrEvent? targetOverride,
    NostrEvent? requestOverride,
  }) =>
      GuardedFixtureInput(
        target: targetOverride ?? note,
        profile: profile,
        request: requestOverride ?? request,
        expectedSender: _sender,
        amountMsats: amount,
        network: network,
        context: context,
        provider: provider ?? fakeProvider(),
        journal: journalOverride ?? journal,
        relay: relay,
        loopbackPort: loopbackPort,
        timeout: timeout,
        responseTimeout: responseTimeout,
        holdBeforeReserve: holdBeforeReserve,
        holdAfterReserve: holdAfterReserve,
      );

  Future<LocalFakeNwcRelay> relay({
    bool holdEose = false,
    FakeRelayAction? onPublish,
  }) =>
      LocalFakeNwcRelay.start(
        onPublish ??
            (socket, sub, event) => sendFakeResponse(socket, sub, event),
        holdEose: holdEose,
      );

  test(
    'real inspectors, reservation, final gate and loopback NWC are ordered',
    () async {
      String? persisted;
      String? sentInvoice;
      final wallet = await relay(
        onPublish: (socket, sub, event) async {
          final found = await journal.lookup(
            network: ZapInvoiceNetwork.bitcoin,
            paymentHash: _hash,
          );
          persisted = found.requestId;
          final content = await nip44.Nip44.decryptMessage(
            event.content,
            testWalletSecret,
            event.pubkey,
          );
          sentInvoice =
              (jsonDecode(content) as Map)['params']['invoice'] as String;
          await sendFakeResponse(socket, sub, event);
        },
      );
      addTearDown(wallet.close);
      final attempt = input(wallet);
      final result = await owner.start(owner.issue(), attempt);
      expect(result, GuardedFixtureResult.matchingObservation);
      expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
      expect(
        RegExp(r'^[0-9a-f]{64}$').hasMatch(attempt.signedRequestId ?? ''),
        isTrue,
      );
      expect(attempt.finalGateCalls, 1);
      expect(wallet.requests, hasLength(1));
      expect(persisted, wallet.requests.single.id);
      expect(persisted, attempt.signedRequestId);
      expect(sentInvoice, invoice);
      await _waitReleased(owner);
    },
  );

  test(
    'same action cannot be started twice even with a different invoice',
    () async {
      final hold = Completer<void>();
      final provider = fakeProvider(providerHold: hold.future);
      final wallet = await relay();
      addTearDown(wallet.close);
      final action = owner.issue();
      final first = owner.start(action, input(wallet, provider: provider));
      await provider.providerStarted.future;
      final secondProvider = fakeProvider(invoiceOverride: 'different-invoice');
      expect(
        await owner.start(action, input(wallet, provider: secondProvider)),
        GuardedFixtureResult.alreadyUsed,
      );
      expect(secondProvider.providerStarted.isCompleted, isFalse);
      hold.complete();
      expect(await first, GuardedFixtureResult.matchingObservation);
      expect(
        await owner.start(action, input(wallet)),
        GuardedFixtureResult.alreadyUsed,
      );
      expect(wallet.requests, hasLength(1));
      await _waitReleased(owner);
    },
  );

  test(
    'cancelled provider work retains bounded owner slot until it settles',
    () async {
      final hold = Completer<void>();
      final provider = fakeProvider(providerHold: hold.future);
      final wallet = await relay();
      addTearDown(wallet.close);
      final action = owner.issue();
      final run = owner.start(action, input(wallet, provider: provider));
      await provider.providerStarted.future;
      action.cancel();
      expect(await run, GuardedFixtureResult.stopped);
      expect(owner.active, 1);
      final blocked = owner.issue();
      expect(
        await owner.start(blocked, input(wallet)),
        GuardedFixtureResult.stopped,
      );
      hold.complete();
      await _waitReleased(owner);
      expect(
        await owner.start(blocked, input(wallet)),
        GuardedFixtureResult.alreadyUsed,
      );
      expect(wallet.sockets, isEmpty);
    },
  );

  test(
    'cancel after actual reservation retains row, handles late error, and prevents any socket',
    () async {
      final hold = Completer<void>();
      final wallet = await relay();
      addTearDown(wallet.close);
      final attempt = input(wallet, holdAfterReserve: hold.future);
      final action = owner.issue();
      final run = owner.start(action, attempt);
      await attempt.reservationReturned.future
          .timeout(const Duration(seconds: 3));
      expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
      action.cancel();
      expect(await run, GuardedFixtureResult.unknown);
      expect(owner.active, 1);
      expect(wallet.sockets, isEmpty);
      hold.completeError(StateError('late callback error after cancel'));
      await attempt.reservationSettled.future
          .timeout(const Duration(seconds: 3));
      await _waitReleased(owner);
      final row = await ZapNwcAttemptJournal(
        journal.path,
        continuityId: continuityId,
      ).lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(row.status, ZapNwcJournalLookupStatus.found);
      expect(row.requestId, attempt.signedRequestId);
      expect(wallet.requests, isEmpty);
    },
  );

  test(
    'late reservation commit after cancellation is fenced and stays unknown',
    () async {
      final hold = Completer<void>();
      final wallet = await relay();
      addTearDown(wallet.close);
      final attempt = input(wallet, holdBeforeReserve: hold.future);
      final action = owner.issue();
      final run = owner.start(action, attempt);
      await attempt.reservationStarted.future
          .timeout(const Duration(seconds: 3));
      action.cancel();
      expect(await run, GuardedFixtureResult.unknown);
      expect(owner.active, 1);
      hold.complete();
      await attempt.reservationSettled.future
          .timeout(const Duration(seconds: 3));
      expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
      final row = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(row.status, ZapNwcJournalLookupStatus.found);
      expect(row.requestId, attempt.signedRequestId);
      expect(wallet.sockets, isEmpty);
      await _waitReleased(owner);
    },
  );

  test('request ID conflict stops before a socket', () async {
    final hold = Completer<void>();
    final wallet = await relay();
    addTearDown(wallet.close);
    final attempt = input(wallet, holdBeforeReserve: hold.future);
    final run = owner.start(owner.issue(), attempt);
    await attempt.reservationStarted.future.timeout(const Duration(seconds: 3));
    final other = ZapNwcAttemptJournal(
      journal.path,
      continuityId: continuityId,
    );
    expect(
      await other.reserve(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: '12' * 32,
        walletPubkey: '77' * 32,
        requestId: attempt.signedRequestId!,
      ),
      ZapNwcJournalResult.reserved,
    );
    hold.complete();
    expect(await run, GuardedFixtureResult.unknown);
    expect(attempt.reservationResult, ZapNwcJournalResult.requestConflict);
    expect(wallet.sockets, isEmpty);
    await _waitReleased(owner);
  });

  test('cancel during held subscription stops before publication', () async {
    final wallet = await relay(holdEose: true);
    addTearDown(wallet.close);
    final action = owner.issue();
    final attempt = input(wallet);
    final run = owner.start(action, attempt);
    await wallet.subscribed.future.timeout(const Duration(seconds: 3));
    action.cancel();
    expect(await run, GuardedFixtureResult.unknown);
    expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
    expect(wallet.requests, isEmpty);
    await _waitReleased(owner);
  });

  test(
    'duplicate journal key with distinct request IDs blocks second action before a socket',
    () async {
      final wallet = await relay();
      addTearDown(wallet.close);
      final first = input(wallet);
      expect(
        await owner.start(owner.issue(), first),
        GuardedFixtureResult.matchingObservation,
      );
      await _waitReleased(owner);
      final oldSockets = wallet.sockets.length;
      final duplicate = input(wallet);
      expect(
        await owner.start(owner.issue(), duplicate),
        GuardedFixtureResult.unknown,
      );
      expect(duplicate.signedRequestId, isNotNull);
      expect(duplicate.signedRequestId, isNot(first.signedRequestId));
      expect(duplicate.reservationResult, ZapNwcJournalResult.duplicate);
      expect(wallet.sockets.length, oldSockets);
      expect(wallet.requests, hasLength(1));
      await _waitReleased(owner);

      // Switching to a second connected wallet for the same invoice still
      // blocks locally before opening a socket and preserves walletPubkey.
      final switchedWallet = GuardedFixtureInput(
        target: note,
        profile: profile,
        request: request,
        expectedSender: _sender,
        amountMsats: 21000,
        network: ZapInvoiceNetwork.bitcoin,
        context: context,
        provider: fakeProvider(),
        journal: journal,
        nwcConnection: NwcConnection(
          walletPubkey: bip340.getPublicKey(testSecondWalletSecret),
          relays: ['ws://127.0.0.1:${wallet.server.port}'],
          secret: testClientSecret,
        ),
        relayRoute: NwcRelayRoute.loopbackForTesting(),
      );
      expect(
        await owner.start(owner.issue(), switchedWallet),
        GuardedFixtureResult.unknown,
      );
      expect(switchedWallet.reservationResult, ZapNwcJournalResult.duplicate);
      expect(switchedWallet.finalGateCalls, 0);
      expect(wallet.sockets.length, oldSockets);
      await _waitReleased(owner);
      final row = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(row.walletPubkey, bip340.getPublicKey(testWalletSecret));
      expect(
        row.matchesWallet(bip340.getPublicKey(testSecondWalletSecret)),
        isFalse,
      );

      // Continuity mismatch on journal fails closed before opening a socket.
      final wrongContinuity = input(
        wallet,
        journalOverride:
            ZapNwcAttemptJournal(journal.path, continuityId: 'ff' * 32),
      );
      expect(
        await owner.start(owner.issue(), wrongContinuity),
        GuardedFixtureResult.unknown,
      );
      expect(
        wrongContinuity.reservationResult,
        ZapNwcJournalResult.unavailable,
      );
      expect(wrongContinuity.finalGateCalls, 0);
      expect(wallet.sockets.length, oldSockets);
      await _waitReleased(owner);
    },
  );

  test(
    'notFound and existing foreign-wallet rows remain unknown and never authorize retry',
    () async {
      final missingLookup = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(missingLookup.status, ZapNwcJournalLookupStatus.notFound);
      expect(observeRecovery(missingLookup), TestRecoveryObservation.unknown);

      expect(
        await journal.reserve(
          network: ZapInvoiceNetwork.bitcoin,
          paymentHash: _hash,
          walletPubkey: '99' * 32,
          requestId: '56' * 32,
        ),
        ZapNwcJournalResult.reserved,
      );
      final foreignRow = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(foreignRow.status, ZapNwcJournalLookupStatus.found);
      expect(foreignRow.walletPubkey, '99' * 32);
      expect(foreignRow.requestId, '56' * 32);
      expect(observeRecovery(foreignRow), TestRecoveryObservation.unknown);

      final wallet = await relay();
      addTearDown(wallet.close);
      final attempt = input(wallet);
      expect(
        await owner.start(owner.issue(), attempt),
        GuardedFixtureResult.unknown,
      );
      expect(attempt.reservationResult, ZapNwcJournalResult.duplicate);
      expect(wallet.sockets, isEmpty);
      final after = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(after.status, ZapNwcJournalLookupStatus.found);
      expect(after.walletPubkey, '99' * 32);
      expect(after.requestId, '56' * 32);
      await _waitReleased(owner);
    },
  );

  test('busy journal fails closed before a socket', () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    final db = zapSqlite.open(journal.path, mode: OpenMode.readWrite);
    db.execute('BEGIN IMMEDIATE');
    try {
      final attempt = input(wallet);
      expect(
        await owner.start(owner.issue(), attempt),
        GuardedFixtureResult.unknown,
      );
      expect(attempt.reservationResult, ZapNwcJournalResult.busy);
      expect(wallet.sockets, isEmpty);
      await _waitReleased(owner);
    } finally {
      db.execute('ROLLBACK');
      db.dispose();
    }
  });

  test('missing journal is not reinitialized', () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    final path = '${temp.path}/missing.sqlite';
    final attempt = input(
      wallet,
      journalOverride: ZapNwcAttemptJournal(path, continuityId: continuityId),
    );
    expect(
      await owner.start(owner.issue(), attempt),
      GuardedFixtureResult.unknown,
    );
    expect(attempt.reservationResult, ZapNwcJournalResult.unavailable);
    expect(File(path).existsSync(), isFalse);
    expect(wallet.sockets, isEmpty);
    await _waitReleased(owner);
  });

  test('corrupt journal fails closed without reset or socket', () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    final corruptPath = '${temp.path}/corrupt.sqlite';
    final corruptBytes = utf8.encode('not-a-valid-sqlite-database');
    File(corruptPath).writeAsBytesSync(corruptBytes, flush: true);
    final attempt = input(
      wallet,
      journalOverride: ZapNwcAttemptJournal(
        corruptPath,
        continuityId: continuityId,
      ),
    );
    expect(
      await owner.start(owner.issue(), attempt),
      GuardedFixtureResult.unknown,
    );
    expect(attempt.reservationResult, ZapNwcJournalResult.unavailable);
    expect(File(corruptPath).readAsBytesSync(), corruptBytes);
    expect(wallet.sockets, isEmpty);
    await _waitReleased(owner);
  });

  final revisions = <String, void Function(GuardedFixtureContext)>{
    'sender': (c) => c.senderRevision++,
    'profile': (c) => c.profileRevision++,
    'wallet': (c) => c.walletRevision++,
    'route': (c) => c.routingRevision++,
    'deadline': (c) => c.tick += 100,
    'expired invoice': (c) =>
        c.wallTime = c.wallTime.add(const Duration(hours: 2)),
    'clock rollback': (c) =>
        c.wallTime = c.wallTime.subtract(const Duration(seconds: 1)),
  };
  for (final entry in revisions.entries) {
    test('${entry.key} change after subscription stops before publication',
        () async {
      final wallet = await relay(holdEose: true);
      addTearDown(wallet.close);
      final attempt = input(wallet);
      final run = owner.start(owner.issue(), attempt);
      await wallet.subscribed.future.timeout(const Duration(seconds: 3));
      entry.value(context);
      wallet.releaseEose();
      expect(await run, GuardedFixtureResult.unknown);
      expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
      expect(attempt.finalGateCalls, 1);
      expect(wallet.requests, isEmpty);
      await _waitReleased(owner);
    });
  }

  for (final signed in [false, true]) {
    test(
      '${signed ? "signed" : "malformed"} early relay EVENT stops candidate and leaves reservation unknown',
      () async {
        final wallet = await relay(holdEose: true);
        addTearDown(wallet.close);
        final attempt = input(wallet);
        final run = owner.start(owner.issue(), attempt);
        await wallet.subscribed.future.timeout(const Duration(seconds: 3));
        final (socket, sub) = wallet.subscriptions.single;
        if (signed) {
          final clientPubkey = NostrEvent.sign(
            privateKeyHex: testClientSecret,
            kind: 1,
            content: '',
          ).pubkey;
          await _sendCustomNwcReply(
            socket,
            sub,
            clientPubkey: clientPubkey,
            taggedRequestId: attempt.signedRequestId!,
            payload: {
              'result_type': 'pay_invoice',
              'result': {'preimage': '55' * 32},
            },
          );
        } else {
          socket.add(jsonEncode(['EVENT', sub, {}]));
        }
        expect(await run, GuardedFixtureResult.unknown);
        expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
        expect(attempt.finalGateCalls, 0);
        expect(wallet.requests, isEmpty);
        await _waitReleased(owner);
      },
    );
  }

  test('cancel after publication remains unknown and does not resend',
      () async {
    final wallet = await relay(onPublish: (_, __, ___) async {});
    addTearDown(wallet.close);
    final action = owner.issue();
    final attempt = input(wallet, responseTimeout: const Duration(seconds: 2));
    final run = owner.start(action, attempt);
    await wallet.published.future.timeout(const Duration(seconds: 3));
    action.cancel();
    expect(await run, GuardedFixtureResult.unknown);
    expect(
      await owner.start(action, input(wallet)),
      GuardedFixtureResult.alreadyUsed,
    );
    expect(wallet.requests, hasLength(1));
    await _waitReleased(owner);
  });

  test('delayed valid response within timeout returns matchingObservation',
      () async {
    final wallet = await relay(
      onPublish: (socket, sub, event) async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await sendFakeResponse(socket, sub, event);
      },
    );
    addTearDown(wallet.close);
    expect(
      await owner.start(
        owner.issue(),
        input(wallet, responseTimeout: const Duration(milliseconds: 400)),
      ),
      GuardedFixtureResult.matchingObservation,
    );
    expect(wallet.requests, hasLength(1));
    await _waitReleased(owner);
  });

  test('late response after responseTimeout remains unknown without resend',
      () async {
    final wallet = await relay(
      onPublish: (socket, sub, event) async {
        await Future<void>.delayed(const Duration(milliseconds: 220));
        try {
          await sendFakeResponse(socket, sub, event);
        } catch (_) {}
      },
    );
    addTearDown(wallet.close);
    expect(
      await owner.start(
        owner.issue(),
        input(wallet, responseTimeout: const Duration(milliseconds: 90)),
      ),
      GuardedFixtureResult.unknown,
    );
    expect(wallet.requests, hasLength(1));
    await _waitReleased(owner);
  });

  test('wrong fake-wallet preimage remains unknown', () async {
    final wallet = await relay(
      onPublish: (socket, sub, event) =>
          sendFakeResponse(socket, sub, event, preimage: '66' * 32),
    );
    addTearDown(wallet.close);
    expect(
      await owner.start(owner.issue(), input(wallet)),
      GuardedFixtureResult.unknown,
    );
    expect(wallet.requests, hasLength(1));
    await _waitReleased(owner);
  });

  test('silence after publication remains unknown', () async {
    final wallet = await relay(onPublish: (_, __, ___) async {});
    addTearDown(wallet.close);
    expect(
      await owner.start(owner.issue(), input(wallet)),
      GuardedFixtureResult.unknown,
    );
    expect(wallet.requests, hasLength(1));
    await _waitReleased(owner);
  });

  for (final mode in [
    'wrong wallet',
    'wrong request',
    'wrong method',
    'wallet error',
    'malformed ciphertext',
  ]) {
    test('$mode fake response remains unknown', () async {
      final wallet = await relay(
        onPublish: (socket, sub, event) async {
          switch (mode) {
            case 'wrong wallet':
              await sendFakeResponse(socket, sub, event, signer: 'cc' * 32);
            case 'wrong request':
              await sendFakeResponse(socket, sub, event, eventId: '34' * 32);
            case 'wrong method':
              await _sendCustomNwcReply(
                socket,
                sub,
                clientPubkey: event.pubkey,
                taggedRequestId: event.id,
                payload: {
                  'result_type': 'get_balance',
                  'result': {'preimage': '55' * 32},
                },
              );
            case 'wallet error':
              await _sendCustomNwcReply(
                socket,
                sub,
                clientPubkey: event.pubkey,
                taggedRequestId: event.id,
                payload: {
                  'result_type': 'pay_invoice',
                  'error': {
                    'code': 'PAYMENT_FAILED',
                    'message': 'ambiguous upstream error',
                  },
                },
              );
            case 'malformed ciphertext':
              await _sendCustomNwcReply(
                socket,
                sub,
                clientPubkey: event.pubkey,
                taggedRequestId: event.id,
                payload: const {},
                rawCipherOverride: 'not-valid-nip44-ciphertext',
              );
          }
        },
      );
      addTearDown(wallet.close);
      expect(
        await owner.start(
          owner.issue(),
          input(wallet, responseTimeout: const Duration(milliseconds: 200)),
        ),
        GuardedFixtureResult.unknown,
      );
      expect(wallet.requests, hasLength(1));
      await _waitReleased(owner);
    });
  }

  test('callback cancellation retains slot until fake callback settles',
      () async {
    final hold = Completer<void>();
    final provider = fakeProvider(callbackHold: hold.future);
    final wallet = await relay();
    addTearDown(wallet.close);
    final action = owner.issue();
    final run = owner.start(action, input(wallet, provider: provider));
    await provider.callbackStarted.future.timeout(const Duration(seconds: 3));
    action.cancel();
    expect(await run, GuardedFixtureResult.stopped);
    expect(owner.active, 1);
    expect(wallet.sockets, isEmpty);
    hold.complete();
    await _waitReleased(owner);
  });

  test('deadline cancels stalled provider without detaching its owner slot',
      () async {
    final hold = Completer<void>();
    final provider = fakeProvider(providerHold: hold.future);
    final wallet = await relay();
    addTearDown(wallet.close);
    final run = owner.start(
      owner.issue(),
      input(
        wallet,
        provider: provider,
        timeout: const Duration(milliseconds: 300),
      ),
    );
    await provider.providerStarted.future.timeout(const Duration(seconds: 3));
    expect(await run, GuardedFixtureResult.stopped);
    expect(owner.active, 1);
    expect(wallet.sockets, isEmpty);
    hold.complete();
    await _waitReleased(owner);
  });

  test('failed post-reservation fixture gate keeps row and stops before socket',
      () async {
    final hold = Completer<void>();
    final wallet = await relay();
    addTearDown(wallet.close);
    final attempt = input(wallet, holdAfterReserve: hold.future);
    final run = owner.start(owner.issue(), attempt);
    await attempt.reservationReturned.future
        .timeout(const Duration(seconds: 3));
    hold.completeError(StateError('synthetic gate failure'));
    expect(await run, GuardedFixtureResult.unknown);
    expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
    expect(wallet.sockets, isEmpty);
    final row = await journal.lookup(
      network: ZapInvoiceNetwork.bitcoin,
      paymentHash: _hash,
    );
    expect(row.status, ZapNwcJournalLookupStatus.found);
    await _waitReleased(owner);
  });

  test(
      'wrong request signature and unsupported target kind stop before reserve',
      () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    final forged = NostrEvent(
      id: request.id,
      pubkey: request.pubkey,
      createdAt: request.createdAt,
      kind: request.kind,
      tags: request.tags,
      content: request.content,
      sig: '00' * 64,
    );
    final forgedAttempt = input(wallet, requestOverride: forged);
    expect(
      await owner.start(owner.issue(), forgedAttempt),
      GuardedFixtureResult.stopped,
    );
    expect(forgedAttempt.reservationStarted.isCompleted, isFalse);
    await _waitReleased(owner);

    final nonNoteTarget = NostrEvent.sign(
      privateKeyHex: '11' * 32,
      kind: 30023,
      createdAt: note.createdAt,
      content: 'addressable article',
    );
    final unsupportedAttempt = input(wallet, targetOverride: nonNoteTarget);
    expect(
      await owner.start(owner.issue(), unsupportedAttempt),
      GuardedFixtureResult.stopped,
    );
    expect(unsupportedAttempt.reservationStarted.isCompleted, isFalse);
    expect(wallet.sockets, isEmpty);
    await _waitReleased(owner);
  });

  test('wrong-version journal is not migrated or reset', () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    for (final legacyVersion in [1, 2]) {
      final db = zapSqlite.open(journal.path, mode: OpenMode.readWrite);
      db.execute('PRAGMA user_version = $legacyVersion');
      db.dispose();
      final attempt = input(wallet);
      expect(
        await owner.start(owner.issue(), attempt),
        GuardedFixtureResult.unknown,
      );
      expect(attempt.reservationResult, ZapNwcJournalResult.unavailable);
      expect(wallet.sockets, isEmpty);
      final check = zapSqlite.open(journal.path, mode: OpenMode.readOnly);
      expect(
        check.select('PRAGMA user_version').single.values.single,
        legacyVersion,
      );
      check.dispose();
      await _waitReleased(owner);
    }
  });

  test('full journal stops without eviction or socket', () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    final db = zapSqlite.open(journal.path, mode: OpenMode.readWrite);
    db.execute('BEGIN IMMEDIATE');
    final statement = db.prepare(
      'INSERT INTO attempts (key, wallet_pubkey, request_id) VALUES (?, ?, ?)',
    );
    for (var n = 0; n < ZapNwcAttemptJournal.maxEntries; n++) {
      final hex = n.toRadixString(16).padLeft(64, '0');
      statement.execute(['bitcoin:$hex', '77' * 32, hex]);
    }
    statement.dispose();
    db.execute('COMMIT');
    db.dispose();
    final attempt = input(wallet);
    expect(
      await owner.start(owner.issue(), attempt),
      GuardedFixtureResult.unknown,
    );
    expect(attempt.reservationResult, ZapNwcJournalResult.full);
    expect(wallet.sockets, isEmpty);
    final check = zapSqlite.open(journal.path, mode: OpenMode.readOnly);
    expect(
      check.select('SELECT count(*) AS n FROM attempts').single['n'],
      ZapNwcAttemptJournal.maxEntries,
    );
    check.dispose();
    await _waitReleased(owner);
  });

  test('action tokens and inputs are owner-bound, bounded and never recycled',
      () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    final other = GuardedFixtureOwner(maxActions: 1);
    final token = other.issue();
    expect(
      await owner.start(token, input(wallet)),
      GuardedFixtureResult.alreadyUsed,
    );
    expect(() => other.issue(), throwsStateError);

    final sharedInput = input(wallet);
    expect(
      await owner.start(owner.issue(), sharedInput),
      GuardedFixtureResult.matchingObservation,
    );
    await _waitReleased(owner);
    expect(
      await owner.start(owner.issue(), sharedInput),
      GuardedFixtureResult.stopped,
    );
    expect(wallet.requests, hasLength(1));
  });

  test('caller tag mutation after start cannot corrupt snapshotted events',
      () async {
    final hold = Completer<void>();
    final mutableTags =
        request.tags.map((tag) => List<String>.of(tag)).toList();
    final mutableRequest = NostrEvent(
      id: request.id,
      pubkey: request.pubkey,
      createdAt: request.createdAt,
      kind: request.kind,
      tags: mutableTags,
      content: request.content,
      sig: request.sig,
    );
    final provider = fakeProvider(providerHold: hold.future);
    final wallet = await relay();
    addTearDown(wallet.close);
    final run = owner.start(
      owner.issue(),
      input(wallet, provider: provider, requestOverride: mutableRequest),
    );
    await provider.providerStarted.future.timeout(const Duration(seconds: 3));
    mutableTags.clear();
    hold.complete();
    expect(await run, GuardedFixtureResult.matchingObservation);
    expect(wallet.requests, hasLength(1));
    await _waitReleased(owner);
  });

  test('vetted cross-host HTTPS callback succeeds end-to-end', () async {
    final wallet = await relay();
    addTearDown(wallet.close);
    final attempt = input(
      wallet,
      provider: fakeProvider(
        bodyOverride: _provider(
          callback: 'https://callback.example.net/lnurlp/alice/cb?ref=1',
        ),
      ),
    );
    expect(
      await owner.start(owner.issue(), attempt),
      GuardedFixtureResult.matchingObservation,
    );
    expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
    expect(attempt.finalGateCalls, 1);
    expect(wallet.requests, hasLength(1));
    await _waitReleased(owner);
  });

  final failures = <String, GuardedFakeProvider Function()>{
    'bad provider': () => fakeProvider(bodyOverride: '{}'),
    'oversized provider': () =>
        fakeProvider(bodyOverride: _provider(extra: 'x' * 17000)),
    'wrong profile snapshot': () => fakeProvider(profileId: 'ff' * 32),
    'wrong routing revision': () => fakeProvider(routingRevision: 99),
    'unsafe local callback host': () => fakeProvider(
          bodyOverride: _provider(callback: 'https://other.local/callback'),
        ),
    'cleartext cross-host callback': () => fakeProvider(
          bodyOverride:
              _provider(callback: 'http://callback.example.net/callback'),
        ),
    'conflicting callback query': () => fakeProvider(
          bodyOverride: _provider(
            callback: 'https://callback.example.net/callback?amount=21000',
          ),
        ),
    'callback LNURL error status with pr': () => fakeProvider(
          callbackBodyOverride: jsonEncode({
            'status': 'ERROR',
            'reason': 'failed',
            'pr': invoice,
          }),
        ),
    'callback non-200 status': () => fakeProvider(callbackStatusCode: 302),
    'altered request bytes': () => fakeProvider(sentRequestOverride: '{}'),
    'invalid invoice': () => fakeProvider(invoiceOverride: 'not-an-invoice'),
  };
  for (final entry in failures.entries) {
    test('${entry.key} stops before reservation or relay', () async {
      final wallet = await relay();
      addTearDown(wallet.close);
      final attempt = input(wallet, provider: entry.value());
      expect(
        await owner.start(owner.issue(), attempt),
        GuardedFixtureResult.stopped,
      );
      expect(attempt.reservationStarted.isCompleted, isFalse);
      expect(wallet.sockets, isEmpty);
      await _waitReleased(owner);
    });
  }

  test(
    'wrong amount, wrong network, expired invoice and bad loopback port stop before reservation',
    () async {
      final wallet = await relay();
      addTearDown(wallet.close);
      expect(
        await owner.start(owner.issue(), input(wallet, amount: 21001)),
        GuardedFixtureResult.stopped,
      );
      await _waitReleased(owner);
      expect(
        await owner.start(
          owner.issue(),
          input(wallet, network: ZapInvoiceNetwork.testnet),
        ),
        GuardedFixtureResult.stopped,
      );
      await _waitReleased(owner);
      expect(
        await owner.start(owner.issue(), input(null, loopbackPort: 0)),
        GuardedFixtureResult.stopped,
      );
      await _waitReleased(owner);
      expect(
        await owner.start(owner.issue(), input(wallet, loopbackPort: 9999)),
        GuardedFixtureResult.stopped,
      );
      await _waitReleased(owner);
      context.wallTime = context.wallTime.add(const Duration(hours: 2));
      expect(
        await owner.start(owner.issue(), input(wallet)),
        GuardedFixtureResult.stopped,
      );
      await _waitReleased(owner);
      expect(wallet.sockets, isEmpty);
    },
  );
}
