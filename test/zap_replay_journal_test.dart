import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_replay_journal.dart';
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
  late ZapReplayJournal journal;
  late String path;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('zap-journal-test-');
    path = '${temp.path}/journal.json';
    journal = ZapReplayJournal(path);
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

  test(
      'reopened journal identifies replays and permanently quarantines conflicts',
      () async {
    expect(await journal.initializeNew(), ZapReplayStatus.applied);
    final a = receipt();
    final first = (await verify([a])).currentEvidence()!;
    final recorded = await journal.record(first);
    expect(recorded.status, ZapReplayStatus.applied);
    expect(recorded.decisions.values.single, ZapReplayDisposition.firstSeen);
    expect(() => recorded.decisions.clear(), throwsUnsupportedError);
    final replay =
        (await verify([receipt(created: 1700000101)])).currentEvidence()!;
    expect(
        (await ZapReplayJournal(path).record(replay)).decisions.values.single,
        ZapReplayDisposition.alreadySeen);
    final conflicting = receipt(
        request: fixture('provider-P-valid.json'),
        invoice: fixture('provider-P-valid.txt').trim());
    final conflictBatch = await verify([a, conflicting]);
    expect(conflictBatch.currentAggregate(), isNull);
    final conflict =
        await ZapReplayJournal(path).record(conflictBatch.currentEvidence()!);
    expect(conflict.decisions.values.single, ZapReplayDisposition.conflict);
    final afterRestart = (await verify([a])).currentEvidence()!;
    expect(
        (await ZapReplayJournal(path).record(afterRestart))
            .decisions
            .values
            .single,
        ZapReplayDisposition.conflict);
  });

  test('independent hashes are tracked separately across batches', () async {
    await journal.initializeNew();
    final a = (await verify([receipt()])).currentEvidence()!;
    expect((await journal.record(a)).decisions.values.single,
        ZapReplayDisposition.firstSeen);
    final other = receipt(
        invoice: fixture('invoice-other-hash.txt').trim(), preimage: '66');
    final b = (await verify([other])).currentEvidence()!;
    expect((await journal.record(b)).decisions.values.single,
        ZapReplayDisposition.firstSeen);
    final both = (await verify([receipt(), other])).currentEvidence()!;
    expect((await journal.record(both)).decisions.values,
        everyElement(ZapReplayDisposition.alreadySeen));
  });

  test('stale batches and failed/missing/corrupt stores never yield decisions',
      () async {
    final batch = (await verify([receipt()])).currentEvidence()!;
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
    await journal.initializeNew();
    await File(path).writeAsString('{corrupt');
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
    await File(path).delete();
    expect((await journal.record(batch)).decisions, isEmpty);
    workflow.cancel();
    expect((await journal.record(batch)).status, ZapReplayStatus.stale);
    expect(batch.currentCandidates(), isNull);
  });

  test('exclusive owner, explicit initialization and orphan lock fail closed',
      () async {
    final batch = (await verify([receipt()])).currentEvidence()!;
    await File('$path.lock').create(exclusive: true);
    expect(await journal.initializeNew(), ZapReplayStatus.busy);
    expect((await journal.record(batch)).status, ZapReplayStatus.busy);
    await File('$path.lock').delete();
    expect(await journal.initializeNew(), ZapReplayStatus.applied);
    expect(await journal.initializeNew(), ZapReplayStatus.unavailable);
    final attempts = await Future.wait(
        [journal.record(batch), ZapReplayJournal(path).record(batch)]);
    expect(attempts.where((a) => a.status == ZapReplayStatus.applied),
        hasLength(1));
    expect(
        attempts.where((a) => a.status == ZapReplayStatus.busy), hasLength(1));
    expect((await journal.record(batch)).decisions.values.single,
        ZapReplayDisposition.alreadySeen);
  });

  test('capacity is never evicted to admit a new hash', () async {
    await journal.initializeNew();
    final records = <String, String>{};
    for (var i = 0; i < ZapReplayJournal.maxEntries; i++) {
      records['bitcoin:${i.toRadixString(16).padLeft(64, '0')}'] = 'aa' * 32;
    }
    final contents = jsonEncode({'version': 1, 'records': records});
    await File(path).writeAsString(contents);
    final batch = (await verify([receipt()])).currentEvidence()!;
    expect((await journal.record(batch)).status, ZapReplayStatus.unavailable);
    expect(await File(path).readAsString(), contents);
  });
  test('cancellation while acquiring the file lock yields no decisions',
      () async {
    await journal.initializeNew();
    final batch = (await verify([receipt()])).currentEvidence()!;
    final before = await File(path).readAsString();
    final pending = journal.record(batch);
    workflow.cancel();
    final result = await pending;
    expect(result.status, ZapReplayStatus.stale);
    expect(result.decisions, isEmpty);
    expect(await File(path).readAsString(), before);
  });

  test('bad schema, oversized or truncated files are not recreated', () async {
    await journal.initializeNew();
    final batch = (await verify([receipt()])).currentEvidence()!;
    for (final contents in [
      '',
      '{"version":2,"records":{}}',
      '{"version":1,"records":{"bitcoin:bad":"conflict"}}',
      'x' * (ZapReplayJournal.maxBytes + 1),
    ]) {
      await File(path).writeAsString(contents);
      final result = await journal.record(batch);
      expect(result.status, ZapReplayStatus.unavailable);
      expect(result.decisions, isEmpty);
      expect(await File(path).readAsString(), contents);
    }
  });

  test(
      'conflicts persist even when another payment remains in a partial subtotal',
      () async {
    await journal.initializeNew();
    final other = receipt(
        invoice: fixture('invoice-other-hash.txt').trim(), preimage: '66');
    final conflict = receipt(
        request: fixture('provider-P-valid.json'),
        invoice: fixture('provider-P-valid.txt').trim());
    final result = await verify([receipt(), conflict, other]);
    expect(result.status, ZapWorkflowStatus.partial);
    expect(result.currentAggregate()!.entries, hasLength(1));
    final decisions =
        (await journal.record(result.currentEvidence()!)).decisions.values;
    expect(decisions, contains(ZapReplayDisposition.conflict));
    expect(decisions, contains(ZapReplayDisposition.firstSeen));
    final after = (await verify([receipt()])).currentEvidence()!;
    expect((await ZapReplayJournal(path).record(after)).decisions.values.single,
        ZapReplayDisposition.conflict);
  });
}
