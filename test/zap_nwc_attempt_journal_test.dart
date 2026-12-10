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
  final hash = 'aa' * 32;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('nwc-attempt-test-');
    path = '${dir.path}/attempts.sqlite';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ZapNwcJournalResult> reserve(ZapNwcAttemptJournal store,
          {String? value, ZapInvoiceNetwork chain = network}) =>
      store.reserve(network: chain, paymentHash: value ?? hash);

  test('requires explicit initialization and retains reservation on reopen',
      () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    expect(File(path).existsSync(), isFalse);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    expect(await store.initializeNew(), ZapNwcJournalResult.unavailable);
    expect(await reserve(store), ZapNwcJournalResult.reserved);
    expect(await reserve(ZapNwcAttemptJournal(path), value: hash.toUpperCase()),
        ZapNwcJournalResult.duplicate);
    expect(
        await reserve(ZapNwcAttemptJournal(path),
            chain: ZapInvoiceNetwork.testnet),
        ZapNwcJournalResult.reserved);
  });

  test('rejects invalid data and refuses a missing or corrupt journal',
      () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await reserve(store, value: 'x' * 64), ZapNwcJournalResult.invalid);
    expect(File(path).existsSync(), isFalse);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    File(path).writeAsStringSync('not-a-database');
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    File(path).deleteSync();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    expect(File(path).existsSync(), isFalse);
  });

  test('rejects an altered schema rather than trusting results', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute(
        'CREATE TRIGGER surprise AFTER INSERT ON attempts BEGIN DELETE FROM attempts; END');
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
  });

  test('records and reopens request correlation without overwriting', () async {
    final store = ZapNwcAttemptJournal(path);
    final requestId = '12' * 32;
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    expect((await store.lookup(network: network, paymentHash: hash)).status,
        ZapNwcJournalLookupStatus.notFound);
    expect(
        await store.reserve(
            network: network,
            paymentHash: hash,
            requestId: requestId.toUpperCase()),
        ZapNwcJournalResult.reserved);
    final reopened = ZapNwcAttemptJournal(path);
    final found = await reopened.lookup(network: network, paymentHash: hash);
    expect(found.status, ZapNwcJournalLookupStatus.found);
    expect(found.requestId, requestId);
    expect(
        await reopened.reserve(
            network: network, paymentHash: hash, requestId: '34' * 32),
        ZapNwcJournalResult.duplicate);
    expect(
        (await reopened.lookup(network: network, paymentHash: hash)).requestId,
        requestId);
    expect(
        await reopened.reserve(
            network: network, paymentHash: 'bb' * 32, requestId: requestId),
        ZapNwcJournalResult.requestConflict);
    expect(
        await reopened.reserve(
            network: network, paymentHash: 'cc' * 32, requestId: 'invalid'),
        ZapNwcJournalResult.invalid);
    expect(
        (await reopened.lookup(network: network, paymentHash: 'invalid'))
            .status,
        ZapNwcJournalLookupStatus.invalid);
  });

  test('unrecorded id stays uncorrelated and cannot be added on retry',
      () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    expect(await reserve(store), ZapNwcJournalResult.reserved);
    final lookup = await store.lookup(network: network, paymentHash: hash);
    expect(lookup.status, ZapNwcJournalLookupStatus.uncorrelated);
    expect(lookup.requestId, isNull);
    expect(
        await store.reserve(
            network: network, paymentHash: hash, requestId: '12' * 32),
        ZapNwcJournalResult.duplicate);
    expect((await store.lookup(network: network, paymentHash: hash)).status,
        ZapNwcJournalLookupStatus.uncorrelated);
  });

  test('old schema version fails closed, with no silent migration', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute('DROP TABLE attempts');
    db.execute(
        'CREATE TABLE attempts (key TEXT PRIMARY KEY NOT NULL) WITHOUT ROWID');
    db.execute('PRAGMA user_version = 1');
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    expect((await store.lookup(network: network, paymentHash: hash)).status,
        ZapNwcJournalLookupStatus.unavailable);
    expect(await store.initializeNew(), ZapNwcJournalResult.unavailable);
  });

  test('malformed or duplicated stored request ids fail closed', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute('INSERT INTO attempts (key, request_id) VALUES (?, ?)',
        ['bitcoin:$hash', 'bad-id']);
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
    expect((await store.lookup(network: network, paymentHash: hash)).status,
        ZapNwcJournalLookupStatus.unavailable);
  });

  test('duplicated stored request ids fail closed', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute('INSERT INTO attempts (key, request_id) VALUES (?, ?)',
        ['bitcoin:$hash', '12' * 32]);
    db.execute('INSERT INTO attempts (key, request_id) VALUES (?, ?)',
        ['bitcoin:${'bb' * 32}', '12' * 32]);
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
  });

  // Zero-timeout locking guarantees neither progress nor a winner. Preserve
  // the safety invariant, and accept zero winners only when every call is busy.
  int expectAtMostOneWinner(
      List<ZapNwcJournalResult> results, ZapNwcJournalResult collision) {
    final reason =
        'Reservation results: ${results.map((r) => r.name).join(', ')}';
    expect(
        results.every((r) =>
            r == ZapNwcJournalResult.reserved ||
            r == collision ||
            r == ZapNwcJournalResult.busy),
        isTrue,
        reason: reason);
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
            [ZapNwcJournalResult.busy], ZapNwcJournalResult.duplicate),
        0);
    expect(
        expectAtMostOneWinner([
          ZapNwcJournalResult.reserved,
          ZapNwcJournalResult.duplicate,
          ZapNwcJournalResult.busy,
        ], ZapNwcJournalResult.duplicate),
        1);
    for (final bad in [
      [ZapNwcJournalResult.reserved, ZapNwcJournalResult.reserved],
      [ZapNwcJournalResult.busy, ZapNwcJournalResult.unavailable],
      [ZapNwcJournalResult.busy, ZapNwcJournalResult.duplicate],
      [ZapNwcJournalResult.busy, ZapNwcJournalResult.invalid],
    ]) {
      expect(() => expectAtMostOneWinner(bad, ZapNwcJournalResult.duplicate),
          throwsA(isA<TestFailure>()));
    }
    expect(
        () => expectAtMostOneWinner(
            [ZapNwcJournalResult.busy, ZapNwcJournalResult.requestConflict],
            ZapNwcJournalResult.requestConflict),
        throwsA(isA<TestFailure>()));
  });

  test('same request id cannot be bound to two payment hashes', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final requestId = '12' * 32;
    final hashes = [hash, 'bb' * 32];
    final results = await Future.wait(hashes.map((h) =>
        ZapNwcAttemptJournal(path)
            .reserve(network: network, paymentHash: h, requestId: requestId)));
    expectAtMostOneWinner(results, ZapNwcJournalResult.requestConflict);
    for (var i = 0; i < hashes.length; i++) {
      final observed =
          await store.lookup(network: network, paymentHash: hashes[i]);
      if (results[i] == ZapNwcJournalResult.reserved) {
        expect(observed.status, ZapNwcJournalLookupStatus.found);
        expect(observed.requestId, requestId);
      } else {
        expect(observed.status, ZapNwcJournalLookupStatus.notFound);
      }
    }
  });

  test('concurrent stores cannot both reserve the same key', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final results = await Future.wait(
        List.generate(8, (_) => reserve(ZapNwcAttemptJournal(path))));
    final winners =
        expectAtMostOneWinner(results, ZapNwcJournalResult.duplicate);
    final observed = await store.lookup(network: network, paymentHash: hash);
    expect(
        observed.status,
        winners == 1
            ? ZapNwcJournalLookupStatus.uncorrelated
            : ZapNwcJournalLookupStatus.notFound);
    // The local absence of a record is not permission to retry a payment.
    if (winners == 1) {
      expect(await reserve(ZapNwcAttemptJournal(path)),
          ZapNwcJournalResult.duplicate);
    }
  });

  test('held reader can make every simultaneous reservation busy', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final reader = zapSqlite.open(path, mode: OpenMode.readWrite);
    try {
      reader.execute('BEGIN');
      // Retain a shared read lock until after all reserve calls return.
      reader.select('SELECT count(*) AS n FROM attempts');
      final results = await Future.wait(
          List.generate(8, (_) => reserve(ZapNwcAttemptJournal(path))));
      expect(results, everyElement(ZapNwcJournalResult.busy),
          reason:
              'Reservation results: ${results.map((r) => r.name).join(', ')}');
      expect(expectAtMostOneWinner(results, ZapNwcJournalResult.duplicate), 0);
      final sameId = await Future.wait([
        hash,
        'bb' * 32
      ].map((h) => ZapNwcAttemptJournal(path)
          .reserve(network: network, paymentHash: h, requestId: '12' * 32)));
      expect(sameId, everyElement(ZapNwcJournalResult.busy));
      expect(expectAtMostOneWinner(sameId, ZapNwcJournalResult.requestConflict),
          0);
    } finally {
      reader.execute('ROLLBACK');
      reader.dispose();
    }
    // This is only a local observation in a controlled test. A missing record
    // does not establish that a payment is safe to retry.
    expect((await store.lookup(network: network, paymentHash: hash)).status,
        ZapNwcJournalLookupStatus.notFound);
  });

  test('stress independent simultaneous reservation batches', () async {
    const batches = 200;
    final totals = <String, int>{};
    var noWinner = 0;
    var multipleWinners = 0;
    var unexpectedResults = 0;
    for (var i = 0; i < batches; i++) {
      final batchPath = '${dir.path}/stress-$i.sqlite';
      expect(await ZapNwcAttemptJournal(batchPath).initializeNew(),
          ZapNwcJournalResult.created);
      final results = await Future.wait(
          List.generate(8, (_) => reserve(ZapNwcAttemptJournal(batchPath))));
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
        // A duplicate without a reported winner is also unexpected here.
        if (results.any((r) => r == ZapNwcJournalResult.duplicate)) {
          unexpectedResults++;
        }
      }
      if (winners > 1) multipleWinners++;
    }
    // Only result categories and counts are printed: no hashes or paths.
    // ignore: avoid_print
    print('Journal contention: batches=$batches, totals=$totals, '
        'zeroWinners=$noWinner, multipleWinners=$multipleWinners, '
        'unexpected=$unexpectedResults');
    expect(multipleWinners, 0);
    expect(unexpectedResults, 0);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('one instance remains busy until its in-flight reserve settles',
      () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final first = reserve(store);
    expect(await reserve(store), ZapNwcJournalResult.busy);
    expect(await first, ZapNwcJournalResult.reserved);
    expect(await reserve(store), ZapNwcJournalResult.duplicate);
  });

  test('unexpected stored values fail closed', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute('INSERT INTO attempts (key) VALUES (?)', ['garbage']);
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.unavailable);
  });

  test('busy lock and capacity fail closed without evicting', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final db = zapSqlite.open(path, mode: OpenMode.readWrite);
    db.execute('BEGIN IMMEDIATE');
    expect(await reserve(ZapNwcAttemptJournal(path)), ZapNwcJournalResult.busy);
    for (var i = 0; i < ZapNwcAttemptJournal.maxEntries; i++) {
      db.execute('INSERT INTO attempts (key) VALUES (?)',
          ['bitcoin:${i.toRadixString(16).padLeft(64, '0')}']);
    }
    db.execute('COMMIT');
    db.dispose();
    expect(await reserve(store), ZapNwcJournalResult.full);
    expect(
        await reserve(store, value: '0' * 64), ZapNwcJournalResult.duplicate);
  });

  test('restoring an older valid backup is NOT detected', () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    final backup = File(path).copySync('${dir.path}/old.sqlite');
    expect(await reserve(store), ZapNwcJournalResult.reserved);
    backup.copySync(path);
    // This demonstrates the limitation, not safe recovery or payment authority.
    expect(await reserve(ZapNwcAttemptJournal(path)),
        ZapNwcJournalResult.reserved);
  });

  test('recovery after killing an uncommitted writer preserves prior commit',
      () async {
    final store = ZapNwcAttemptJournal(path);
    expect(await store.initializeNew(), ZapNwcJournalResult.created);
    expect(await reserve(store), ZapNwcJournalResult.reserved);
    final worker = await Process.start(
        'dart', ['test/support/nwc_attempt_crash_worker.dart', path]);
    try {
      final line = await worker.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 20));
      expect(line, 'uncommitted');
      expect(worker.kill(ProcessSignal.sigkill), isTrue);
      await worker.exitCode.timeout(const Duration(seconds: 10));
      expect(await reserve(ZapNwcAttemptJournal(path)),
          ZapNwcJournalResult.duplicate);
      expect(await reserve(ZapNwcAttemptJournal(path), value: 'bb' * 32),
          ZapNwcJournalResult.reserved);
    } finally {
      worker.kill(ProcessSignal.sigkill);
    }
  }, skip: !Platform.isLinux);
}
