import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_verification_workflow.dart';

const dir = 'test/fixtures/zap_validation';
String file(String name) => File('$dir/$name').readAsStringSync();
NostrEvent eventFile(String name) => NostrEvent.fromJsonVerified(
    jsonDecode(file(name)) as Map<String, dynamic>)!;

class Operation implements ZapProviderLookupOperation {
  final completer = Completer<ZapProviderLookupResponse>();
  @override
  Future<ZapProviderLookupResponse> get result => completer.future;
  @override
  void cancel() {
    if (!completer.isCompleted) {
      completer.completeError(StateError('cancelled'));
    }
  }
}

class Lookup implements ZapProviderLookup {
  Lookup(this.provider, {this.automatic = true});
  final String provider;
  final bool automatic;
  final urls = <Uri>[];
  final operations = <Operation>[];
  final waiters = <int, Completer<void>>{};
  @override
  ZapProviderLookupOperation start(Uri url) {
    urls.add(url);
    final op = Operation();
    operations.add(op);
    for (final entry in waiters.entries) {
      if (operations.length >= entry.key && !entry.value.isCompleted) {
        entry.value.complete();
      }
    }
    if (automatic) respond(op);
    return op;
  }

  void respond(Operation op) => op.completer.complete(ZapProviderLookupResponse(
      statusCode: 200,
      body: jsonEncode({'allowsNostr': true, 'nostrPubkey': provider})));
  Future<void> started(int count) {
    if (operations.length >= count) return Future.value();
    return (waiters[count] ??= Completer<void>())
        .future
        .timeout(const Duration(seconds: 10));
  }
}

void main() {
  final target = eventFile('target.json');
  final description = file('request.json');
  final invoice = file('invoice.txt').trim();
  NostrEvent sign(String key, int kind, List<List<String>> tags,
          {String content = '', int created = 1700000100}) =>
      NostrEvent.sign(
          privateKeyHex: key * 32,
          kind: kind,
          tags: tags,
          content: content,
          createdAt: created);
  final provider = sign('33', 0, []).pubkey;
  NostrEvent profile(String name, {int created = 1700000000}) =>
      sign('11', 0, [],
          content: jsonEncode({'lud16': '$name@zaptest.example.org'}),
          created: created);
  final originalProfile = profile('alice');
  NostrEvent receipt(
          {String? request,
          String? bolt,
          String preimage = '55',
          int created = 1700000100,
          String key = '33'}) =>
      sign(
          key,
          9735,
          [
            ['p', target.pubkey],
            ['e', target.id],
            ['description', request ?? description],
            ['bolt11', bolt ?? invoice],
            ['preimage', preimage * 32],
          ],
          created: created);
  ZapVerificationInput input(NostrEvent receipt, {NostrEvent? profileEvent}) =>
      ZapVerificationInput(
          receipt: receipt,
          target: target,
          profile: profileEvent ?? originalProfile);
  final fixedNow =
      DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true);
  var generation = 0;
  var currentId = originalProfile.id;
  late Lookup lookup;
  late ZapProviderResolver resolver;
  late ZapVerificationWorkflow workflow;
  setUp(() {
    generation = 0;
    currentId = originalProfile.id;
    lookup = Lookup(provider);
    resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => generation);
    workflow = ZapVerificationWorkflow(
        resolver: resolver,
        routingGeneration: () => generation,
        isCurrentProfile: (pubkey, id) =>
            pubkey == target.pubkey && id == currentId);
  });
  Future<ZapWorkflowResult> run(Iterable<ZapVerificationInput> inputs) =>
      workflow.inspect(
          inputs: inputs, network: ZapInvoiceNetwork.bitcoin, now: fixedNow);

  test(
      'background validation deduplicates identical payments deterministically',
      () async {
    final a = receipt(created: 1700000100);
    final b = receipt(created: 1700000101);
    final result = await run([input(b), input(a), input(a)]);
    expect(result.status, ZapWorkflowStatus.complete);
    final agg = result.currentAggregate()!;
    expect(agg.entries, hasLength(1));
    final sortedIds = [a.id, b.id]..sort();
    expect(agg.entries.single.receiptId, sortedIds.first);
    expect(agg.msatsByTarget[target.id], 21000);
    expect(agg.ignoredDuplicates, 2);
    expect(agg.conflictedPayments, 0);
    expect(lookup.urls, hasLength(1));
    expect(() => agg.entries.clear(), throwsUnsupportedError);
    expect(() => agg.msatsByTarget.clear(), throwsUnsupportedError);
  });

  test('independent valid payment hashes are summed once each', () async {
    final other =
        receipt(bolt: file('invoice-other-hash.txt').trim(), preimage: '66');
    final result = await run([input(receipt()), input(other), input(other)]);
    expect(result.status, ZapWorkflowStatus.complete);
    final aggregate = result.currentAggregate()!;
    expect(aggregate.entries, hasLength(2));
    expect(aggregate.msatsByTarget[target.id], 42000);
    expect(aggregate.ignoredDuplicates, 1);
  });

  test('same payment hash with conflicting valid invoices is not counted',
      () async {
    final conflict = receipt(
        request: file('provider-P-valid.json'),
        bolt: file('provider-P-valid.txt').trim());
    final result = await run([input(receipt()), input(conflict)]);
    expect(result.status, ZapWorkflowStatus.unavailable);
    expect(result.currentAggregate(), isNull);
  });

  test(
      'invalid receipts cannot poison valid duplicate IDs or become zero totals',
      () async {
    final valid = receipt();
    final forged = NostrEvent(
        id: valid.id,
        pubkey: valid.pubkey,
        createdAt: valid.createdAt,
        kind: valid.kind,
        tags: valid.tags,
        content: 'tampered',
        sig: valid.sig);
    final result = await run([input(forged), input(valid)]);
    expect(result.status, ZapWorkflowStatus.partial);
    final agg = result.currentAggregate()!;
    expect(agg.entries.single.receiptId, valid.id);
    expect(agg.msatsByTarget[target.id], 21000);
    expect(agg.unverifiedInputs, 1);
    final empty = await run([input(forged)]);
    expect(empty.status, ZapWorkflowStatus.unavailable);
    expect(empty.currentAggregate(), isNull);
  });

  test('bounds batches before starting isolates or provider lookups', () async {
    expect((await run([])).status, ZapWorkflowStatus.unavailable);
    expect((await run(List.filled(65, input(receipt())))).status,
        ZapWorkflowStatus.unavailable);
    final valid = receipt();
    final large = NostrEvent(
        id: valid.id,
        pubkey: valid.pubkey,
        createdAt: valid.createdAt,
        kind: valid.kind,
        content: 'x' * 4097,
        sig: valid.sig,
        tags: valid.tags);
    expect((await run([input(large)])).status, ZapWorkflowStatus.unavailable);
    expect(lookup.urls, isEmpty);
    expect(
        () => ZapVerificationWorkflow(
            resolver: resolver,
            routingGeneration: () => 0,
            isCurrentProfile: (_, __) => true,
            parallelism: 5),
        throwsArgumentError);
  });

  test('snapshot remains stable if caller mutates receipt after submission',
      () async {
    final value = receipt();
    final pending = run([input(value)]);
    value.tags.add(['p', '00' * 32]);
    final result = await pending;
    expect(value.verify(), isFalse);
    expect(result.status, ZapWorkflowStatus.complete);
    expect(result.currentAggregate()!.entries.single.receiptId, value.id);
  });

  test('point-of-use rechecks profile, routing, cache expiry and cancel',
      () async {
    var clock = DateTime.utc(2026);
    var tick = Duration.zero;
    resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => generation,
        clock: () => clock,
        monotonicClock: () => tick,
        successTtl: const Duration(minutes: 1));
    workflow = ZapVerificationWorkflow(
        resolver: resolver,
        routingGeneration: () => generation,
        isCurrentProfile: (pubkey, id) =>
            pubkey == target.pubkey && id == currentId);
    final first = await run([input(receipt())]);
    expect(first.currentAggregate(), isNotNull);
    currentId = '00' * 32;
    expect(first.currentAggregate(), isNull);
    currentId = originalProfile.id;
    expect(first.currentAggregate(), isNotNull);
    generation++;
    expect(first.currentAggregate(), isNull);
    final second = await run([input(receipt())]);
    expect(second.currentAggregate(), isNotNull);
    clock = clock.add(const Duration(seconds: 10));
    tick += const Duration(minutes: 1);
    expect(second.currentAggregate(), isNull);
    final third = await run([input(receipt())]);
    expect(third.currentAggregate(), isNotNull);
    workflow.cancel();
    expect(third.currentAggregate(), isNull);
  });

  test('a new batch supersedes the previous snapshot even when unavailable',
      () async {
    final first = await run([input(receipt())]);
    expect(first.currentAggregate(), isNotNull);
    final second = await run([]);
    expect(second.status, ZapWorkflowStatus.unavailable);
    expect(first.currentAggregate(), isNull);
  });

  test('cancel before local worker finishes prevents provider lookup',
      () async {
    final pending = run([input(receipt())]);
    workflow.cancel();
    final result = await pending;
    expect(result.status, ZapWorkflowStatus.invalidated);
    expect(result.currentAggregate(), isNull);
    expect(lookup.urls, isEmpty);
  });

  test('batch character budget fails closed before network access', () async {
    final oversizedTarget = NostrEvent(
        id: target.id,
        pubkey: target.pubkey,
        createdAt: target.createdAt,
        kind: target.kind,
        tags: target.tags,
        content: 'x' * 96000,
        sig: target.sig);
    final job = ZapVerificationInput(
        receipt: receipt(), target: oversizedTarget, profile: originalProfile);
    final result = await run(List.filled(11, job));
    expect(result.status, ZapWorkflowStatus.unavailable);
    expect(lookup.urls, isEmpty);
  });

  test('cancel does not release capacity or accept late provider results',
      () async {
    lookup = Lookup(provider, automatic: false);
    resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => generation);
    workflow = ZapVerificationWorkflow(
        resolver: resolver,
        routingGeneration: () => generation,
        isCurrentProfile: (pubkey, id) =>
            pubkey == target.pubkey && id == currentId);
    final pending = run([input(receipt())]);
    await lookup.started(1);
    workflow.cancel();
    expect((await run([input(receipt())])).status, ZapWorkflowStatus.busy);
    lookup.respond(lookup.operations.single);
    final result = await pending;
    expect(result.status, ZapWorkflowStatus.invalidated);
    expect(result.currentAggregate(), isNull);
  });

  for (final change in ['profile', 'routing']) {
    test('$change change while provider lookup is pending rejects result',
        () async {
      lookup = Lookup(provider, automatic: false);
      resolver = ZapProviderResolver(
          lookup: lookup, routingGeneration: () => generation);
      workflow = ZapVerificationWorkflow(
          resolver: resolver,
          routingGeneration: () => generation,
          isCurrentProfile: (pubkey, id) =>
              pubkey == target.pubkey && id == currentId);
      final pending = run([input(receipt())]);
      await lookup.started(1);
      if (change == 'profile') {
        currentId = '00' * 32;
      } else {
        generation++;
      }
      lookup.respond(lookup.operations.single);
      final result = await pending;
      expect(
          result.status,
          change == 'routing'
              ? ZapWorkflowStatus.invalidated
              : ZapWorkflowStatus.unavailable);
      expect(result.currentAggregate(), isNull);
    });
  }

  test('worker lanes cap concurrent pending provider lookups', () async {
    lookup = Lookup(provider, automatic: false);
    resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => generation);
    workflow = ZapVerificationWorkflow(
        resolver: resolver,
        routingGeneration: () => generation,
        isCurrentProfile: (_, __) => true,
        parallelism: 2);
    final pending = run([
      input(receipt(), profileEvent: profile('alice', created: 1)),
      input(receipt(), profileEvent: profile('bob', created: 2)),
      input(receipt(), profileEvent: profile('carol', created: 3)),
    ]);
    await lookup.started(2);
    expect(lookup.operations, hasLength(2));
    lookup.respond(lookup.operations.first);
    await lookup.started(3);
    lookup.respond(lookup.operations[1]);
    lookup.respond(lookup.operations[2]);
    // Three distinct profiles for one hash are ambiguous, even in this test.
    final result = await pending;
    expect(result.status, ZapWorkflowStatus.unavailable);
    expect(result.currentAggregate(), isNull);
  });
}
