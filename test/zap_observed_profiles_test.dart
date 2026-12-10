import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_observed_profiles.dart';

NostrEvent profile(String key, int time, String content,
        {int kind = 0, List<List<String>> tags = const []}) =>
    NostrEvent.sign(
        privateKeyHex: key * 32,
        kind: kind,
        content: content,
        createdAt: time,
        tags: tags);

void main() {
  final old = profile('11', 1, jsonEncode({'lud16': 'old@example.com'}));
  final newer = profile('11', 2, jsonEncode({'name': 'no lightning'}), tags: [
    ['t', 'tag']
  ]);
  final other = profile('22', 2, jsonEncode({'lud16': 'other@example.com'}));
  final sameA = profile('11', 3, '{"lud16":"a@example.com"}');
  final sameB = profile('11', 3, '{"lud16":"b@example.com"}');
  final expectedTie = sameA.id.compareTo(sameB.id) < 0 ? sameA : sameB;

  test('selects signed latest observed and retains profiles without lud16',
      () async {
    final result = await selectObservedZapProfiles(
        authors: {old.pubkey}, observed: [newer, old, other]);
    expect(result.inputWithinLimits, isTrue);
    expect(result.profiles.keys, [old.pubkey]);
    expect(result.profiles[old.pubkey]!.id, newer.id);
    expect(result.profiles[old.pubkey]!.content, newer.content);
    expect(result.blockedAuthors, isEmpty);
  });

  test('same timestamp chooses lower event ID regardless of delivery order',
      () async {
    for (final list in [
      [sameA, sameB],
      [sameB, sameA]
    ]) {
      final result = await selectObservedZapProfiles(
          authors: {old.pubkey}, observed: list);
      expect(result.profiles[old.pubkey]!.id, expectedTie.id);
    }
  });

  test('previous observations prevent rollback from partial relay replies',
      () async {
    final result = await selectObservedZapProfiles(
        authors: {old.pubkey}, previous: [newer], observed: [old]);
    expect(result.profiles[old.pubkey]!.id, newer.id);
    final none = await selectObservedZapProfiles(
        authors: {old.pubkey}, previous: [newer], observed: []);
    expect(none.profiles[old.pubkey]!.id, newer.id);
  });

  test('rejects forged events, even if they reuse a real ID', () async {
    final forged = NostrEvent(
        id: newer.id,
        pubkey: newer.pubkey,
        createdAt: 9000,
        kind: 0,
        tags: newer.tags,
        content: '{"lud16":"fake@evil.com"}',
        sig: newer.sig);
    final wrongKind = profile('11', 5000, '{}', kind: 1);
    final result = await selectObservedZapProfiles(
        authors: {old.pubkey}, observed: [forged, wrongKind, old]);
    expect(result.profiles[old.pubkey]!.id, old.id);
  });

  test('oversized input blocks author instead of rolling back to older profile',
      () async {
    final oversized = NostrEvent(
        id: newer.id,
        pubkey: newer.pubkey,
        createdAt: 2,
        kind: 0,
        tags: const [],
        content: 'x' * 16385,
        sig: newer.sig);
    final result = await selectObservedZapProfiles(
        authors: {old.pubkey, other.pubkey},
        previous: [old],
        observed: [oversized, other]);
    expect(result.blockedAuthors, contains(old.pubkey));
    expect(result.profiles.containsKey(old.pubkey), isFalse);
    expect(result.profiles[other.pubkey]!.id, other.id);
    final partial = await selectObservedZapProfiles(
        authors: {old.pubkey},
        previous: [old],
        observed: [],
        previouslyBlocked: {old.pubkey});
    expect(partial.profiles, isEmpty);
    expect(partial.blockedAuthors, contains(old.pubkey));
  });

  test('bounded inputs fail closed rather than silently truncating', () async {
    final result = await selectObservedZapProfiles(
        authors: {old.pubkey}, observed: List.filled(513, old));
    expect(result.inputWithinLimits, isFalse);
    expect(result.profiles, isEmpty);
    final bad =
        await selectObservedZapProfiles(authors: {'invalid'}, observed: [old]);
    expect(bad.inputWithinLimits, isFalse);
    expect(bad.profiles, isEmpty);
  });

  test('captures immutable snapshots before crossing the isolate', () async {
    final pending =
        selectObservedZapProfiles(authors: {newer.pubkey}, observed: [newer]);
    newer.tags[0][1] = 'changed after call';
    final result = await pending;
    final selected = result.profiles[newer.pubkey]!;
    expect(selected.tags[0][1], 'tag');
    expect(selected.verify(), isTrue);
    expect(() => selected.tags[0][1] = 'mutated', throwsUnsupportedError);
    expect(() => result.profiles.clear(), throwsUnsupportedError);
  });
}
