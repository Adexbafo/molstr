import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_relay_collection.dart';

void main() {
  NostrEvent sign(String key, int kind, int time,
          {String content = '', List<List<String>> tags = const []}) =>
      NostrEvent.sign(
          privateKeyHex: key * 32,
          kind: kind,
          createdAt: time,
          content: content,
          tags: tags);
  final old =
      sign('11', 0, 1, content: jsonEncode({'lud16': 'old@example.org'}));
  final newer = sign('11', 0, 2,
      content: jsonEncode({'lud16': 'new@example.org'}),
      tags: [
        ['t', 'x']
      ]);
  final target = sign('11', 1, 3, content: 'note');
  NostrEvent receipt() => sign('22', 9735, 4, tags: [
        ['e', target.id],
        ['p', target.pubkey]
      ]);
  var generation = 0;
  ZapRelayCollection collection({Set<String> relays = const {'one', 'two'}}) =>
      ZapRelayCollection(
          relayIds: relays,
          authors: {target.pubkey},
          targetIds: {target.id},
          routingGeneration: () => generation);
  setUp(() {
    generation = 0;
  });

  test('preserves signed profiles and immutable raw receipts across relays',
      () async {
    final c = collection();
    final r = receipt();
    c.add('one', old);
    c.add('two', newer);
    c.add('one', r);
    r.tags[0][1] = '00' * 32;
    c.endOfStoredEvents('one');
    c.endOfStoredEvents('two');
    final result = (await c.finish())!;
    expect(result.profiles.profiles[target.pubkey]!.id, newer.id);
    expect(result.receipts.single.tags.first[1], target.id);
    expect(() => result.receipts.clear(), throwsUnsupportedError);
    expect(() => result.receipts.single.tags.first.clear(),
        throwsUnsupportedError);
    expect(await c.finish(), isNull);
  });

  test('retains newer previous profile, blocked state and NIP-01 tie-break',
      () async {
    final c = collection();
    c.add('one', old);
    c.endOfStoredEvents('one');
    c.endOfStoredEvents('two');
    final result = (await c.finish(previousProfiles: [newer]))!;
    expect(result.profiles.profiles[target.pubkey]!.id, newer.id);
    final d = collection();
    d.add('one', newer);
    d.endOfStoredEvents('one');
    d.endOfStoredEvents('two');
    final blocked = (await d.finish(previouslyBlocked: {target.pubkey}))!;
    expect(blocked.profiles.blockedAuthors, contains(target.pubkey));
    expect(blocked.profiles.profiles, isEmpty);
  });

  test('forged copies cannot suppress independently verified profile',
      () async {
    final forged = NostrEvent(
        id: newer.id,
        pubkey: newer.pubkey,
        createdAt: 10000,
        kind: 0,
        content: '{}',
        tags: newer.tags,
        sig: newer.sig);
    final c = collection();
    c.add('one', forged);
    c.add('two', newer);
    c.endOfStoredEvents('one');
    c.endOfStoredEvents('two');
    expect((await c.finish())!.profiles.profiles[target.pubkey]!.id, newer.id);
  });

  test(
      'incomplete, explicit failure, unknown source and post-EOSE event fail closed',
      () async {
    final partial = collection();
    partial.endOfStoredEvents('one');
    expect(await partial.finish(), isNull);
    final failed = collection();
    failed.fail();
    failed.endOfStoredEvents('one');
    failed.endOfStoredEvents('two');
    expect(await failed.finish(), isNull);
    final foreign = collection();
    foreign.add('three', old);
    foreign.endOfStoredEvents('one');
    foreign.endOfStoredEvents('two');
    expect(await foreign.finish(), isNull);
    final late = collection();
    late.endOfStoredEvents('one');
    late.add('one', old);
    late.endOfStoredEvents('two');
    expect(await late.finish(), isNull);
  });

  test('routing change invalidates both before and during profile verification',
      () async {
    final c = collection();
    c.endOfStoredEvents('one');
    c.endOfStoredEvents('two');
    generation++;
    expect(await c.finish(), isNull);
    final d = collection();
    d.add('one', newer);
    d.endOfStoredEvents('one');
    d.endOfStoredEvents('two');
    final pending = d.finish();
    generation++;
    expect(await pending, isNull);
  });

  test('caps receipt count, event size and message count without truncating',
      () async {
    final c = collection();
    for (var i = 0; i <= ZapRelayCollection.maxReceipts; i++) {
      c.add('one', receipt());
    }
    c.endOfStoredEvents('one');
    c.endOfStoredEvents('two');
    expect(await c.finish(), isNull);
    final oversized = NostrEvent(
        id: old.id,
        pubkey: old.pubkey,
        createdAt: 10,
        kind: 0,
        tags: const [],
        content: 'x' * 16385,
        sig: old.sig);
    final d = collection();
    d.add('one', oversized);
    d.endOfStoredEvents('one');
    d.endOfStoredEvents('two');
    expect(await d.finish(), isNull);
    final e = collection();
    for (var i = 0; i <= ZapRelayCollection.maxMessages; i++) {
      e.add('one', target);
    }
    e.endOfStoredEvents('one');
    e.endOfStoredEvents('two');
    expect(await e.finish(), isNull);
  });

  test('validates and copies scope, and rejects unsupported scope sizes',
      () async {
    final ids = {'one'};
    final c = collection(relays: ids);
    ids.add('two');
    c.endOfStoredEvents('one');
    expect(await c.finish(), isNotNull);
    expect(() => collection(relays: {}), throwsArgumentError);
    expect(() => collection(relays: {for (var i = 0; i < 9; i++) '$i'}),
        throwsArgumentError);
  });
}
