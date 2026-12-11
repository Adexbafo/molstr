import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late String path;
  const network = ZapInvoiceNetwork.bitcoin;
  const continuityId =
      '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20';
  const otherContinuityId =
      'f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff00112233445566778899aabbccddeeff';
  final hash = 'aa' * 32;
  final walletA = '77' * 32;
  final walletB = '88' * 32;
  var nextRequestSeq = 1;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('nwc-attempt-test-');
    path = '${dir.path}/attempts_v3.sqlite';
    nextRequestSeq = 1;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  ZapNwcAttemptJournal openStore([String? overridePath, String? anchor]) =>
      ZapNwcAttemptJournal(
        overridePath ?? path,
        continuityId: anchor ?? continuityId,
      );

  String freshRequestId() =>
      (nextRequestSeq++).toRadixString(16).padLeft(64, '0');

  Future<ZapNwcJournalResult> reserve(
    ZapNwcAttemptJournal store, {
    String? value,
    ZapInvoiceNetwork chain = network,
    String? wallet,
    String? reqId,
  }) =>
      store.reserve(
        network: chain,
        paymentHash: value ?? hash,
        walletPubkey: wallet ?? walletA,
        requestId: reqId ?? freshRequestId(),
      );

  test(
      'requires explicit initialization, continuity match, and retains reservation across wallets on reopen',
      () async {
    final store = openStore();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    expect(File(path).existsSync(), isFalse);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    expect(await store.verify(), ZapNwcJournalVerifyStatus.ok);
    expect(
      await openStore(path, otherContinuityId).verify(),
      ZapNwcJournalVerifyStatus.continuityMismatch,
    );
    expect(await store.initializeNew(), ZapNwcJournalResult.unavailable);

    final req1 = freshRequestId();
    expect(
      await reserve(store,
          wallet: walletA.toUpperCase(), reqId: req1.toUpperCase()),
      ZapNwcJournalResult.reserved,
    );
    // Same payment hash from the same wallet OR a switched wallet returns duplicate
    // without overwriting the original walletPubkey or requestId.
    expect(
      await reserve(openStore(), value: hash.toUpperCase(), wallet: walletA),
      ZapNwcJournalResult.duplicate,
    );
    expect(
      await reserve(openStore(), value: hash.toUpperCase(), wallet: walletB),
      ZapNwcJournalResult.duplicate,
    );
    final found = await openStore().lookup(network: network, paymentHash: hash);
    expect(found.status, ZapNwcJournalLookupStatus.found);
    expect(found.walletPubkey, walletA);
    expect(found.matchesWallet(walletA.toUpperCase()), isTrue);
    expect(found.matchesWallet(walletB), isFalse);
    expect(found.requestId, req1);

    // Different network is a distinct key.
    expect(
      await reserve(openStore(), chain: ZapInvoiceNetwork.testnet),
      ZapNwcJournalResult.reserved,
    );

    // Mismatched continuityId fails closed on both reserve and lookup.
    expect(
      await reserve(openStore(path, otherContinuityId), value: 'cc' * 32),
      ZapNwcJournalResult.unavailable,
    );
    expect(
      (await openStore(path, otherContinuityId)
              .lookup(network: network, paymentHash: hash))
          .status,
      ZapNwcJournalLookupStatus.unavailable,
    );
  });

  test(
      'rejects invalid continuity/wallet/request/hash inputs and refuses missing, corrupt, symlinked, or WAL-sidecar journals',
      () async {
    expect(
      await openStore(path, 'bad-anchor').initializeNew(),
      ZapNwcJournalResult.invalid,
    );
    expect(
      await openStore(path, 'bad-anchor').verify(),
      ZapNwcJournalVerifyStatus.invalid,
    );
    final store = openStore();
    expect(await reserve(store, value: 'x' * 64), ZapNwcJournalResult.invalid);
    expect(
      await reserve(store, wallet: 'not-a-pubkey'),
      ZapNwcJournalResult.invalid,
    );
    expect(
      await reserve(store, reqId: 'not-a-request-id'),
      ZapNwcJournalResult.invalid,
    );
    expect(File(path).existsSync(), isFalse);

    expect(await store.initializeNew(), ZapNwcJournalResult.created);

    // WAL/SHM sidecar presence fails closed.
    final walFile = File('$path-wal')..writeAsStringSync('unexpected');
    expect(await store.verify(), ZapNwcJournalVerifyStatus.unavailable);
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    walFile.deleteSync();
    expect(await store.verify(), ZapNwcJournalVerifyStatus.ok);

    // Symlinked DB path fails closed.
    final linkPath = '${dir.path}/symlink.sqlite';
    Link(linkPath).createSync(path);
    expect(
      await openStore(linkPath).verify(),
      ZapNwcJournalVerifyStatus.unavailable,
    );
    expect(
      await reserve(openStore(linkPath)),
      ZapNwcJournalResult.unavailable,
    );

    File(path).writeAsStringSync('not-a-database');
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    File(path).deleteSync();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    expect(File(path).existsSync(), isFalse);
  });

  test('rejects an altered schema rather than trusting results', () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute(
      'CREATE TRIGGER surprise AFTER INSERT ON attempts BEGIN DELETE FROM attempts; END',
    );
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
  });

  test('records and reopens wallet + request correlation without overwriting',
      () async {
    final store = openStore();
    final requestId = '12' * 32;
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    expect(
      (await store.lookup(network: network, paymentHash: hash)).status,
      ZapNwcJournalLookupStatus.notFound,
    );
    expect(
      await store.reserve(
        network: network,
        paymentHash: hash,
        walletPubkey: walletA.toUpperCase(),
        requestId: requestId.toUpperCase(),
      ),
      ZapNwcJournalResult.reserved,
    );
    final reopened = openStore();
    final found = await reopened.lookup(network: network, paymentHash: hash);
    expect(found.status, ZapNwcJournalLookupStatus.found);
    expect(found.walletPubkey, walletA);
    expect(found.requestId, requestId);
    expect(
      await reopened.reserve(
        network: network,
        paymentHash: hash,
        walletPubkey: walletB,
        requestId: '34' * 32,
      ),
      ZapNwcJournalResult.duplicate,
    );
    final afterDup = await reopened.lookup(network: network, paymentHash: hash);
    expect(afterDup.walletPubkey, walletA);
    expect(afterDup.requestId, requestId);
    expect(
      await reopened.reserve(
        network: network,
        paymentHash: 'bb' * 32,
        walletPubkey: walletB,
        requestId: requestId,
      ),
      ZapNwcJournalResult.requestConflict,
    );
    expect(
      (await reopened.lookup(network: network, paymentHash: 'invalid')).status,
      ZapNwcJournalLookupStatus.invalid,
    );
  });

  test('old schema versions v1 and v2 fail closed with no silent migration',
      () async {
    for (final legacyVersion in [1, 2]) {
      final legacyPath = '${dir.path}/legacy-v$legacyVersion.sqlite';
      final db = zapSqlite.open(legacyPath);
      db.execute('PRAGMA application_id = 1297758032');
      db.execute('PRAGMA user_version = $legacyVersion');
      if (legacyVersion == 1) {
        db.execute(
          'CREATE TABLE attempts (key TEXT PRIMARY KEY NOT NULL) WITHOUT ROWID',
        );
      } else {
        db.execute(
          'CREATE TABLE attempts (key TEXT PRIMARY KEY NOT NULL, request_id TEXT) WITHOUT ROWID',
        );
      }
      db.dispose();

      final store = openStore(legacyPath);
      expect(await store.verify(), ZapNwcJournalVerifyStatus.unavailable);
      expect(await reserve(store), ZapNwcJournalResult.unavailable);
      expect(
        (await store.lookup(network: network, paymentHash: hash)).status,
        ZapNwcJournalLookupStatus.unavailable,
      );
      expect(await store.initializeNew(), ZapNwcJournalResult.unavailable);
    }
  });

  test(
      'malformed stored wallet/request values and duplicate request_ids fail closed',
      () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute(
      'INSERT INTO attempts (key, wallet_pubkey, request_id) VALUES (?, ?, ?)',
      ['bitcoin:$hash', walletA, '12' * 32],
    );
    // Storage-level UNIQUE constraint directly blocks duplicate request_id.
    expect(
      () => db.execute(
        'INSERT INTO attempts (key, wallet_pubkey, request_id) VALUES (?, ?, ?)',
        ['bitcoin:${'bb' * 32}', walletB, '12' * 32],
      ),
      throwsA(isA<SqliteException>()),
    );
    // Tampering stored wallet_pubkey or request_id fails _validate closed.
    db.execute(
      'UPDATE attempts SET wallet_pubkey = ? WHERE key = ?',
      ['bad-wallet', 'bitcoin:$hash'],
    );
    db.dispose();
    expect(await reserve(store, value: 'cc' * 32),
        ZapNwcJournalResult.unavailable);
    expect(
      (await store.lookup(network: network, paymentHash: hash)).status,
      ZapNwcJournalLookupStatus.unavailable,
    );
  });

  int expectAtMostOneWinner(
    List<ZapNwcJournalResult> results,
    ZapNwcJournalResult collision,
  ) {
    final reason =
        'Reservation results: ${results.map((r) => r.name).join(', ')}';
    expect(
      results.every(
        (r) =>
            r == ZapNwcJournalResult.reserved ||
            r == collision ||
            r == ZapNwcJournalResult.busy,
      ),
      isTrue,
      reason: reason,
    );
    final winners =
        results.where((r) => r == ZapNwcJournalResult.reserved).length;
    expect(winners, lessThanOrEqualTo(1), reason: reason);
    if (winners == 0) {
      expect(results, everyElement(ZapNwcJournalResult.busy), reason: reason);
    }
    return winners;
  }

  test('contention invariant rejects unsafe and ambiguous results', () {
    expect(
      expectAtMostOneWinner(
        [ZapNwcJournalResult.busy],
        ZapNwcJournalResult.duplicate,
      ),
      0,
    );
    expect(
      expectAtMostOneWinner([
        ZapNwcJournalResult.reserved,
        ZapNwcJournalResult.duplicate,
        ZapNwcJournalResult.busy,
      ], ZapNwcJournalResult.duplicate),
      1,
    );
    for (final bad in [
      [ZapNwcJournalResult.reserved, ZapNwcJournalResult.reserved],
      [ZapNwcJournalResult.busy, ZapNwcJournalResult.unavailable],
      [ZapNwcJournalResult.busy, ZapNwcJournalResult.duplicate],
      [ZapNwcJournalResult.busy, ZapNwcJournalResult.invalid],
    ]) {
      expect(
        () => expectAtMostOneWinner(bad, ZapNwcJournalResult.duplicate),
        throwsA(isA<TestFailure>()),
      );
    }
    expect(
      () => expectAtMostOneWinner(
        [ZapNwcJournalResult.busy, ZapNwcJournalResult.requestConflict],
        ZapNwcJournalResult.requestConflict,
      ),
      throwsA(isA<TestFailure>()),
    );
  });

  test('same request id cannot be bound to two payment hashes', () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final requestId = '12' * 32;
    final hashes = [hash, 'bb' * 32];
    final results = await Future.wait(
      hashes.map(
        (h) => openStore().reserve(
          network: network,
          paymentHash: h,
          walletPubkey: walletA,
          requestId: requestId,
        ),
      ),
    );
    expectAtMostOneWinner(results, ZapNwcJournalResult.requestConflict);
    for (var i = 0; i < hashes.length; i++) {
      final observed =
          await store.lookup(network: network, paymentHash: hashes[i]);
      if (results[i] == ZapNwcJournalResult.reserved) {
        expect(observed.status, ZapNwcJournalLookupStatus.found);
        expect(observed.walletPubkey, walletA);
        expect(observed.requestId, requestId);
      } else {
        expect(observed.status, ZapNwcJournalLookupStatus.notFound);
      }
    }
  });

  test('concurrent stores cannot both reserve the same key', () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final results = await Future.wait(
      List.generate(
        8,
        (i) => reserve(openStore(), wallet: i.isEven ? walletA : walletB),
      ),
    );
    final winners =
        expectAtMostOneWinner(results, ZapNwcJournalResult.duplicate);
    final observed = await store.lookup(network: network, paymentHash: hash);
    expect(
      observed.status,
      winners == 1
          ? ZapNwcJournalLookupStatus.found
          : ZapNwcJournalLookupStatus.notFound,
    );
    if (winners == 1) {
      expect(
        await reserve(openStore(), wallet: walletB),
        ZapNwcJournalResult.duplicate,
      );
    }
  });

  test('held reader can make every simultaneous reservation busy', () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final reader = zapSqlite.open(path, mode: OpenMode.readWrite);
    try {
      reader.execute('BEGIN');
      reader.select('SELECT count(*) AS n FROM attempts');
      final results = await Future.wait(
        List.generate(8, (_) => reserve(openStore())),
      );
      expect(
        results,
        everyElement(ZapNwcJournalResult.busy),
        reason: 'Reservation results: ${results.map((r) => r.name).join(', ')}',
      );
      expect(expectAtMostOneWinner(results, ZapNwcJournalResult.duplicate), 0);
      final sameId = await Future.wait(
        [hash, 'bb' * 32].map(
          (h) => openStore().reserve(
            network: network,
            paymentHash: h,
            walletPubkey: walletA,
            requestId: '12' * 32,
          ),
        ),
      );
      expect(sameId, everyElement(ZapNwcJournalResult.busy));
      expect(
        expectAtMostOneWinner(sameId, ZapNwcJournalResult.requestConflict),
        0,
      );
    } finally {
      reader.execute('ROLLBACK');
      reader.dispose();
    }
    expect(
      (await store.lookup(network: network, paymentHash: hash)).status,
      ZapNwcJournalLookupStatus.notFound,
    );
  });

  test('stress independent simultaneous reservation batches', () async {
    const batches = 200;
    final totals = <String, int>{};
    var noWinner = 0;
    var multipleWinners = 0;
    var unexpectedResults = 0;
    for (var i = 0; i < batches; i++) {
      final batchPath = '${dir.path}/stress-$i.sqlite';
      expect(
        await openStore(batchPath).initializeNew(),
        ZapNwcJournalResult.created,
      );
      final results = await Future.wait(
        List.generate(8, (_) => reserve(openStore(batchPath))),
      );
      for (final result in results) {
        totals[result.name] = (totals[result.name] ?? 0) + 1;
        if (result != ZapNwcJournalResult.reserved &&
            result != ZapNwcJournalResult.duplicate &&
            result != ZapNwcJournalResult.busy) {
          unexpectedResults++;
        }
      }
      final winners =
          results.where((r) => r == ZapNwcJournalResult.reserved).length;
      if (winners == 0) {
        noWinner++;
        if (results.any((r) => r == ZapNwcJournalResult.duplicate)) {
          unexpectedResults++;
        }
      }
      if (winners > 1) multipleWinners++;
    }
    // ignore: avoid_print
    print('Journal contention: batches=$batches, totals=$totals, '
        'zeroWinners=$noWinner, multipleWinners=$multipleWinners, '
        'unexpected=$unexpectedResults');
    expect(multipleWinners, 0);
    expect(unexpectedResults, 0);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('one instance remains busy until its in-flight reserve settles',
      () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final first = reserve(store);
    expect(await reserve(store), ZapNwcJournalResult.busy);
    expect(await first, ZapNwcJournalResult.reserved);
    expect(await reserve(store), ZapNwcJournalResult.duplicate);
  });

  test('unexpected stored values fail closed', () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute(
      'INSERT INTO attempts (key, wallet_pubkey, request_id) VALUES (?, ?, ?)',
      ['garbage', walletA, '99' * 32],
    );
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
  });

  test('busy lock and capacity fail closed without evicting', () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute('BEGIN IMMEDIATE');
    expect(await reserve(openStore()), ZapNwcJournalResult.busy);
    for (var i = 0; i < ZapNwcAttemptJournal.maxEntries; i++) {
      final hex = i.toRadixString(16).padLeft(64, '0');
      db.execute(
        'INSERT INTO attempts (key, wallet_pubkey, request_id) VALUES (?, ?, ?)',
        ['bitcoin:$hex', walletA, hex],
      );
    }
    db.execute('COMMIT');
    db.dispose();
    expect(await reserve(store, reqId: 'ff' * 32), ZapNwcJournalResult.full);
    expect(
      await reserve(store, value: '0' * 64, reqId: 'fe' * 32),
      ZapNwcJournalResult.duplicate,
    );
  });

  test(
      'restoring an older valid backup with matching continuity id is NOT detected',
      () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final backup = File(path).copySync('${dir.path}/old.sqlite');
    expect(await reserve(store), ZapNwcJournalResult.reserved);
    backup.copySync(path);
    // Demonstrates the hardware-counter limitation: an older valid copy of the
    // SAME database carries the same continuity_id.
    expect(await reserve(openStore()), ZapNwcJournalResult.reserved);
  });

  test('recovery after killing an uncommitted writer preserves prior commit',
      () async {
    final store = openStore();
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    expect(await reserve(store), ZapNwcJournalResult.reserved);
    final worker = await Process.start(
      'dart',
      ['test/support/nwc_attempt_crash_worker.dart', path],
    );
    try {
      final line = await worker.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 20));
      expect(line, 'uncommitted');
      expect(worker.kill(ProcessSignal.sigkill), isTrue);
      await worker.exitCode.timeout(const Duration(seconds: 10));
      expect(await reserve(openStore()), ZapNwcJournalResult.duplicate);
      expect(
        await reserve(openStore(), value: 'bb' * 32),
        ZapNwcJournalResult.reserved,
      );
    } finally {
      worker.kill(ProcessSignal.sigkill);
    }
  }, skip: !Platform.isLinux);
}
