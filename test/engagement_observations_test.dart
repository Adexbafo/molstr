import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/engagement_observations.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';

EngagementScope _scope(
        {int generation = 0,
        String? viewer = 'alice',
        String relays = 'relay-a',
        int route = 0}) =>
    (
      identity: 'test identity',
      generation: generation,
      viewer: viewer,
      relays: relays,
      route: 'test route',
      routingGeneration: route,
    );

NoteEngagement _counts(
        {Set<String> replies = const {},
        Set<String> likes = const {},
        Set<String> quotes = const {},
        Set<String> reposts = const {}}) =>
    NoteEngagement(
      replies: replies.length,
      replyEventIds: replies,
      likes: likes.length,
      likeAuthors: likes,
      quotes: quotes.length,
      quoteEventIds: quotes,
      reposts: reposts.length,
      repostAuthors: reposts,
    );

void main() {
  test('overlapping relay snapshots union IDs and unique authors, not totals',
      () {
    final store = EngagementObservations();
    final scope = _scope();
    store.record(
        scope,
        'target',
        _counts(
            replies: {'r1'},
            likes: {'alice'},
            quotes: {'q1'},
            reposts: {'bob'}));
    store.record(
        scope,
        'target',
        _counts(
            replies: {'r1', 'r2'},
            likes: {'alice', 'bob'},
            quotes: {'q1', 'q2'},
            reposts: {'bob'}));
    final result = store.read(scope, 'target')!;
    expect(result.replies, 2);
    expect(result.likes, 2);
    expect(result.quotes, 2);
    expect(result.reposts, 1);
    expect(() => result.quoteEventIds!.add('mutate'), throwsUnsupportedError);
  });

  test('duplicate and smaller snapshots do not notify or erase observations',
      () {
    final store = EngagementObservations();
    final scope = _scope();
    var notifications = 0;
    store.addListener(() => notifications++);
    store.record(
        scope, 'target', _counts(replies: {'r1', 'r2'}, likes: {'bob'}));
    final before = store.read(scope, 'target');
    store.record(scope, 'target', _counts(replies: {'r1'}, likes: {'bob'}));
    store.record(scope, 'target', _counts());
    expect(store.read(scope, 'target'), same(before));
    expect(notifications, 1);
  });

  test('scope separates viewer, credentials, configured relays and routing',
      () {
    final store = EngagementObservations();
    store.record(_scope(), 'target', _counts(likes: {'alice'}));
    for (final scope in [
      _scope(viewer: 'bob'),
      _scope(generation: 1),
      _scope(relays: 'relay-b'),
      _scope(route: 1)
    ]) {
      expect(store.read(scope, 'target'), isNull);
    }
    expect(store.read(null, 'target'), isNull);
    expect(store.read(_scope(), 'unrelated'), isNull);
  });

  test('scope, target and per-kind membership bounds are enforced', () {
    final store =
        EngagementObservations(maxScopes: 1, maxTargets: 2, maxMembers: 2);
    store.record(_scope(), 'a', _counts(replies: {'r1', 'r2', 'r3'}));
    expect(store.read(_scope(), 'a')!.replyEventIds, hasLength(2));
    store.record(_scope(), 'b', _counts());
    store.record(_scope(), 'c', _counts());
    expect(store.read(_scope(), 'a'), isNull);
    store.record(_scope(viewer: 'bob'), 'a', _counts());
    expect(store.read(_scope(), 'b'), isNull);
    expect(() => EngagementObservations(maxMembers: 0), throwsArgumentError);
  });

  test('numeric-only snapshots use max lower bound without guessed additions',
      () {
    final merged = reconcileEngagement(
      const NoteEngagement(replies: 5, likes: 3, reposts: 2, quotes: 4),
      _counts(
          replies: {'r1'}, likes: {'alice'}, quotes: {'q1'}, reposts: {'bob'}),
    )!;
    expect(merged.replies, 5);
    expect(merged.likes, 3);
    expect(merged.quotes, 4);
    expect(merged.reposts, 2);
    expect(merged.replyEventIds, isNull);
    expect(merged.likeAuthors, isNull);
  });

  test('first exact snapshot unions accepted IDs and authors without doubling',
      () {
    final accepted = _counts(replies: {'r1'}, likes: {'alice'}, quotes: {'q1'});
    final merged = reconcileEngagement(
        _counts(replies: {'r1', 'r2'}, likes: {'alice', 'bob'}, quotes: {'q1'}),
        accepted)!;
    expect(merged.replies, 2);
    expect(merged.likes, 2);
    expect(merged.quotes, 1);
    expect(reconcileEngagement(null, null), isNull);
    expect(reconcileEngagement(null, accepted), same(accepted));
  });

  test('cache does not absorb numeric guesses or zap subtotals', () {
    final store = EngagementObservations();
    store.record(
        _scope(),
        'target',
        const NoteEngagement(
            replies: 99, likes: 99, reposts: 99, quotes: 99, zapSats: 100));
    final result = store.read(_scope(), 'target')!;
    expect(result.replies, 0);
    expect(result.likes, 0);
    expect(result.quotes, 0);
    expect(result.zapSats, 0);
    expect(
        reconcileEngagement(
                const NoteEngagement(
                    replies: 0, likes: 0, reposts: 0, zapSats: 25),
                result)!
            .zapSats,
        25);
  });

  test('tally supplies immutable quote IDs and unique repost authors', () {
    NostrEvent signed(int kind, List<List<String>> tags, int time) =>
        NostrEvent.sign(
            privateKeyHex: '1' * 64,
            kind: kind,
            content: '',
            tags: tags,
            createdAt: time);
    final quote = signed(
        1,
        [
          ['q', 'target']
        ],
        1);
    final repost = signed(
        6,
        [
          ['e', 'target']
        ],
        2);
    final anotherRepost = signed(
        6,
        [
          ['e', 'target']
        ],
        3);
    final result = tallyNoteEngagement(
        noteIds: ['target'],
        verifiedEvents: [quote, quote, repost, anotherRepost])['target']!;
    expect(result.quoteEventIds, {quote.id});
    expect(result.quotes, 1);
    expect(result.reposts, 1);
    expect(result.repostAuthors, {repost.pubkey});
    expect(() => result.repostAuthors!.clear(), throwsUnsupportedError);
  });
}
