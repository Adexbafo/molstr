import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/accepted_reply_observations.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';

String _id(int value) => value.toRadixString(16).padLeft(64, '0');
NostrEvent _reply(int id,
        {int author = 10,
        int parent = 20,
        int kind = 1,
        bool nested = false}) =>
    NostrEvent(
      id: _id(id),
      pubkey: _id(author),
      createdAt: 100 + id,
      kind: kind,
      content: 'Reply fixture',
      sig: ''.padLeft(128, '0'),
      tags: nested
          ? [
              ['e', _id(99), '', 'root'],
              ['e', _id(parent), '', 'reply']
            ]
          : [
              ['e', _id(parent), '', 'root']
            ],
    );

void main() {
  test('observation capacity must be positive', () {
    expect(() => AcceptedReplyObservations(maxEvents: 0), throwsArgumentError);
  });

  test('observations deduplicate IDs and expose immutable per-target sets', () {
    final store = AcceptedReplyObservations();
    addTearDown(store.dispose);
    var notifications = 0;
    store.addListener(() => notifications++);
    final reply = _reply(1);
    store.recordAccepted(reply);
    final ids = store.idsFor(_id(10), _id(20));
    store.recordAccepted(reply);
    expect(store.length, 1);
    expect(notifications, 1);
    expect(store.idsFor(_id(10), _id(20)), same(ids));
    expect(() => ids.add(_id(2)), throwsUnsupportedError);
  });

  test(
      'nested reply belongs to direct parent and observations stay account scoped',
      () {
    final store = AcceptedReplyObservations();
    addTearDown(store.dispose);
    store.recordAccepted(_reply(1, nested: true));
    store.recordAccepted(_reply(2, author: 11));
    expect(store.idsFor(_id(10), _id(20)), {_id(1)});
    expect(store.idsFor(_id(11), _id(20)), {_id(2)});
    expect(store.idsFor(_id(10), _id(99)), isEmpty);
  });

  test('unrelated insertion preserves set identity and cap evicts oldest IDs',
      () {
    final store = AcceptedReplyObservations(maxEvents: 2);
    addTearDown(store.dispose);
    store.recordAccepted(_reply(1));
    final original = store.idsFor(_id(10), _id(20));
    store.recordAccepted(_reply(2, parent: 21));
    expect(store.idsFor(_id(10), _id(20)), same(original));
    store.recordAccepted(_reply(3, parent: 21));
    expect(store.length, 2);
    expect(store.idsFor(_id(10), _id(20)), isEmpty);
    expect(store.idsFor(_id(10), _id(21)), {_id(2), _id(3)});
  });

  test('non-reply kinds are ignored', () {
    final store = AcceptedReplyObservations();
    addTearDown(store.dispose);
    store.recordAccepted(_reply(1, kind: 7));
    expect(store.length, 0);
  });

  test(
      'relay tally exposes immutable direct reply IDs without duplicate deliveries',
      () {
    final direct = _reply(1);
    final nested = _reply(2, parent: 1, nested: true);
    final counts = tallyNoteEngagement(
        noteIds: [_id(20)], verifiedEvents: [direct, direct, nested])[_id(20)]!;
    expect(counts.replies, 1);
    expect(counts.replyEventIds, {_id(1)});
    expect(() => counts.replyEventIds!.add(_id(2)), throwsUnsupportedError);
  });
}
