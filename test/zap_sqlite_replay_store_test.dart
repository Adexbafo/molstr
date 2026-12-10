import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_replay_journal.dart';
import 'package:molstr/core/payments/zap_sqlite_replay_store.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';
import 'package:molstr/core/payments/zap_verification_workflow.dart';

const dir = 'test/fixtures/zap_validation';
String fixture(String name) => File('$dir/$name').readAsStringSync();

class Operation implements ZapProviderLookupOperation {
  Operation(String key)
      : result = Future.value(ZapProviderLookupResponse(
            statusCode: 200,
            body: jsonEncode({'allowsNostr': true, 'nostrPubkey': key})));
  @override
  final Future<ZapProviderLookupResponse> result;
  @override
  void cancel() {}
}

class Lookup implements ZapProviderLookup {
  Lookup(this.key);
  final String key;
  @override
  ZapProviderLookupOperation start(Uri url) => Operation(key);
}

void main() {
  final target = NostrEvent.fromJsonVerified(
      jsonDecode(fixture('target.json')) as Map<String, dynamic>)!;
  NostrEvent sign(String key, int kind,
          {String content = '',
          List<List<String>> tags = const [],
          int created = 1700000100}) =>
      NostrEvent.sign(
          privateKeyHex: key * 32,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: created);
  final profile = sign('11', 0,
      content: jsonEncode({'lud16': 'alice@zaptest.example.org'}));
  final provider = sign('33', 0).pubkey;
  NostrEvent receipt(
          {String? request,
          String? invoice,
          String preimage = '55',
          int created = 1700000100}) =>
      sign('33', 9735, created: created, tags: [
        ['p', target.pubkey],
        ['e', target.id],
        ['description', request ?? fixture('request.json')],
        ['bolt11', invoice ?? fixture('invoice.txt').trim()],
        ['preimage', preimage * 32],
      ]);
  late Directory temp;
  late ZapVerificationWorkflow workflow;
  late ZapSqliteReplayStore journal;
  late String path;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('zap-journal-test-');
    path = '${temp.path}/journal.sqlite';
    journal = ZapSqliteReplayStore(path);
    final resolver = ZapProviderResolver(
        lookup: Lookup(provider), routingGeneration: () => 0);
    workflow = ZapVerificationWorkflow(
        resolver: resolver,
        routingGeneration: () => 0,
        isCurrentProfile: (p, id) => p == target.pubkey && id == profile.id);
  });
  tearDown(() async {
    await temp.delete(recursive: true);
  });
  Future<ZapWorkflowResult> verify(List<NostrEvent> receipts) =>
      workflow.inspect(
          inputs: [
            for (final r in receipts)
              ZapVerificationInput(receipt: r, target: target, profile: profile)
          ],
          network: ZapInvoiceNetwork.bitcoin,
          now: DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true));

  test('transactional store persists replays and conflicts across reopen',
      () async {
    expect(await journal.initializeNew(), ZapReplayStatus.applied);
    expect(await journal.initializeNew(), ZapReplayStatus.unavailable);
    final a = receipt();
    final first = (await verify([a])).currentEvidence()!;
    expect((await journal.record(first)).decisions.values.single,
        ZapReplayDisposition.firstSeen);
    final replay =
        (await verify([receipt(created: 1700000101)])).currentEvidence()!;
    expect(
        (await ZapSqliteReplayStore(path).record(replay))
            .decisions
            .values
            .single,
        ZapReplayDisposition.alreadySeen);
    final conflict = receipt(
        request: fixture('provider-P-valid.json'),
        invoice: fixture('provider-P-valid.txt').trim());
    final conflicted = await verify([a, conflict]);
    expect(conflicted.currentAggregate(), isNull);
    expect(
        (await journal.record(conflicted.currentEvidence()!))
            .decisions
            .values
            .single,
        ZapReplayDisposition.conflict);
    final later = (await verify([a])).currentEvidence()!;
    expect(
        (await ZapSqliteReplayStore(path).record(later))
            .decisions
            .values
            .single,
        ZapReplayDisposition.conflict);
  });

  test('missing, corrupt, foreign database and stale evidence fail closed',
      () async {
    final batch = (await verify([receipt()])).currentEvidence()!;
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
    await File(path).writeAsString('bad');
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
    await File(path).delete();
    final db = zapSqlite.open(path);
    db.execute('CREATE TABLE unrelated (a TEXT)');
    db.dispose();
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
    workflow.cancel();
    expect((await journal.record(batch)).status, ZapReplayStatus.stale);
  });

  test('busy writer fails without partial changes and succeeds on retry',
      () async {
    await journal.initializeNew();
    final batch = (await verify([receipt()])).currentEvidence()!;
    final db = zapSqlite.open(path);
    db.execute('BEGIN IMMEDIATE');
    expect((await journal.record(batch)).status, ZapReplayStatus.busy);
    db.execute('ROLLBACK');
    db.dispose();
    expect((await journal.record(batch)).decisions.values.single,
        ZapReplayDisposition.firstSeen);
  });

  test('capacity limit rolls back all changes in a multi-key transaction',
      () async {
    await journal.initializeNew();
    final db = zapSqlite.open(path);
    db.execute('BEGIN IMMEDIATE');
    for (var i = 0; i < ZapSqliteReplayStore.maxEntries - 1; i++) {
      db.execute('INSERT INTO replay VALUES (?, ?)',
          ['bitcoin:${i.toRadixString(16).padLeft(64, '0')}', 'aa' * 32]);
    }
    db.execute('COMMIT');
    db.dispose();
    final other = receipt(
        invoice: fixture('invoice-other-hash.txt').trim(), preimage: '66');
    final batch = (await verify([receipt(), other])).currentEvidence()!;
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
    final check = zapSqlite.open(path);
    expect(check.select('SELECT count(*) AS n FROM replay').single['n'],
        ZapSqliteReplayStore.maxEntries - 1);
    check.dispose();
  });

  test('a canceled batch cannot use a late transaction result', () async {
    await journal.initializeNew();
    final batch = (await verify([receipt()])).currentEvidence()!;
    final pending = journal.record(batch);
    workflow.cancel();
    final result = await pending;
    expect(result.status, ZapReplayStatus.stale);
    expect(result.decisions, isEmpty);
  });
  test('SQLite recovers an interrupted uncommitted writer process', () async {
    await journal.initializeNew();
    final first = (await verify([receipt()])).currentEvidence()!;
    expect((await journal.record(first)).decisions.values.single,
        ZapReplayDisposition.firstSeen);
    final worker = await Process.start(
        'dart', ['test/support/sqlite_crash_worker.dart', path]);
    final stderrText = worker.stderr.transform(utf8.decoder).join();
    try {
      final line = await worker.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 20));
      expect(line, 'uncommitted');
      expect(worker.kill(ProcessSignal.sigkill), isTrue);
      await worker.exitCode.timeout(const Duration(seconds: 10));
      final fresh = (await verify([receipt()])).currentEvidence()!;
      final result = await ZapSqliteReplayStore(path).record(fresh);
      expect(result.status, ZapReplayStatus.applied, reason: await stderrText);
      expect(result.decisions.values.single, ZapReplayDisposition.alreadySeen);
    } finally {
      worker.kill(ProcessSignal.sigkill);
    }
  }, skip: !Platform.isLinux);
  test('concurrent stores never both classify the same payment as new',
      () async {
    await journal.initializeNew();
    final batch = (await verify([receipt()])).currentEvidence()!;
    final results = await Future.wait([
      ZapSqliteReplayStore(path).record(batch),
      ZapSqliteReplayStore(path).record(batch),
    ]);
    expect(
        results.where((r) =>
            r.status == ZapReplayStatus.applied &&
            r.decisions.values.single == ZapReplayDisposition.firstSeen),
        hasLength(1));
    expect(
        results.every((r) =>
            r.status == ZapReplayStatus.busy ||
            (r.status == ZapReplayStatus.applied &&
                (r.decisions.values.single == ZapReplayDisposition.firstSeen ||
                    r.decisions.values.single ==
                        ZapReplayDisposition.alreadySeen))),
        isTrue);
    expect((await journal.record(batch)).decisions.values.single,
        ZapReplayDisposition.alreadySeen);
  });
  test('a modified schema fails closed and is not trusted', () async {
    await journal.initializeNew();
    final db = zapSqlite.open(path);
    db.execute(
        'CREATE TRIGGER unexpected AFTER INSERT ON replay BEGIN DELETE FROM replay; END');
    db.dispose();
    final batch = (await verify([receipt()])).currentEvidence()!;
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
  });

  test('one store instance allows at most one operation at a time', () async {
    await journal.initializeNew();
    final batch = (await verify([receipt()])).currentEvidence()!;
    final pending = journal.record(batch);
    expect((await journal.record(batch)).status, ZapReplayStatus.busy);
    expect((await pending).status, ZapReplayStatus.applied);
  });
}
