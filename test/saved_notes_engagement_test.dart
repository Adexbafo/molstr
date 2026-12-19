import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/profile/saved_notes_page.dart';
import 'package:molstr/ui/render/note_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

NostrEvent _event(int kind, String content,
        {List<List<String>> tags = const []}) =>
    NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: 1700000000);
final _note = _event(1, 'Saved note body');
final _reply = _event(1, 'A reply', tags: [
  ['e', _note.id, '', 'reply']
]);
final _like = _event(7, '+', tags: [
  ['e', _note.id]
]);
final _quote = _event(1, 'A quote', tags: [
  ['q', _note.id]
]);

class _Identity extends IdentityService {
  int generation = 0;
  @override
  int get mutationGeneration => generation;
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _note.pubkey, npub: Nip19.npubFromHex(_note.pubkey));
}

class _Relay extends RelayService {
  int noteQueries = 0;
  int countQueries = 0;
  bool failCounts = false;
  Completer<Map<String, NoteEngagement>>? pending;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    final kinds = filter['kinds'] as List?;
    if (kinds?.contains(10003) == true || kinds?.contains(10001) == true) {
      return RelayQueryResult(events: [
        _event(kinds!.first as int, '', tags: [
          ['e', _note.id]
        ]),
      ], respondingRelays: 1);
    }
    if (filter.containsKey('ids')) {
      noteQueries++;
      return RelayQueryResult(events: [_note], respondingRelays: 1);
    }
    return const RelayQueryResult(events: [], respondingRelays: 1);
  }

  @override
  Future<Map<String, NoteEngagement>> fetchNoteEngagement(
      Iterable<String> noteIds, List<String> relays,
      {void Function(Map<String, NoteEngagement>)? onPartial}) async {
    countQueries++;
    if (failCounts) throw StateError('Unavailable');
    if (pending != null) return pending!.future;
    final result = tallyNoteEngagement(
        noteIds: noteIds, verifiedEvents: [_reply, _like, _quote]);
    onPartial?.call(result);
    return result;
  }

  @override
  Future<NoteInteractions> fetchNoteInteractions(
          String id, List<String> relays) async =>
      buildNoteInteractions(
          targetId: id,
          verifiedEvents: [
            _reply,
            _like,
            _quote,
            _event(1, 'Another reply', tags: [
              ['e', _note.id, '', 'reply']
            ])
          ],
          profiles: const {},
          eventRelays: const {},
          connectedRelays: const [],
          failedRelays: const []);
}

Future<void> _show(WidgetTester tester, _Relay relay,
    {_Identity? identity}) async {
  final prefs = await SharedPreferences.getInstance();
  final key = identity ?? _Identity();
  final interactions = Interactions(
      identityService: key,
      relayService: relay,
      relays: const ['wss://example.invalid'],
      preferences: prefs,
      canSign: false,
      moderationViewer: (
        pubkey: _note.pubkey,
        loading: false,
        generation: key.mutationGeneration
      ));
  await tester.pumpWidget(MaterialApp(
      home: SavedNotesPage(interactions: interactions, loadImages: false)));
  await tester.pumpAndSettle();
}

String? _count(WidgetTester tester, String prefix) {
  final button = find
      .byWidgetPredicate((widget) =>
          widget is Tooltip && (widget.message?.startsWith(prefix) ?? false))
      .first;
  final texts = tester.widgetList<Text>(
      find.descendant(of: button, matching: find.byType(Text)));
  return texts.isEmpty ? null : texts.single.data;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Bookmarks and Pinned independently receive verified counts',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay);
    expect(find.text('Saved note body'), findsOneWidget);
    expect(_count(tester, 'Replies'), '1');
    expect(_count(tester, 'Like'), '1');
    expect(_count(tester, 'Quotes'), '1');
    await tester.tap(find.text('Pinned (1)'));
    await tester.pumpAndSettle();
    expect(_count(tester, 'Replies'), '1');
    expect(_count(tester, 'Quotes'), '1');
    expect(relay.noteQueries, 1);
    expect(relay.countQueries, 1);
  });

  testWidgets('Thread observations update Saved without refetching saved notes',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay);
    final card = tester.element(find.byType(NoteCard).first);
    await tester.tap(
        find.byTooltip('Replies & interactions (observed on your relays)'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(_count(tester, 'Replies'), '2');
    expect(relay.noteQueries, 1);
    expect(tester.element(find.byType(NoteCard).first), same(card));
  });

  testWidgets(
      'unavailable counts leave saved content visible without fake zeros',
      (tester) async {
    await _show(tester, _Relay()..failCounts = true);
    expect(find.text('Saved note body'), findsOneWidget);
    expect(_count(tester, 'Replies'), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late account-generation count completion is ignored',
      (tester) async {
    final relay = _Relay()..pending = Completer<Map<String, NoteEngagement>>();
    final identity = _Identity();
    await _show(tester, relay, identity: identity);
    identity.generation++;
    relay.pending!.complete(
        tallyNoteEngagement(noteIds: [_note.id], verifiedEvents: [_reply]));
    await tester.pumpAndSettle();
    expect(find.textContaining('Account or routing changed.'), findsWidgets);
    expect(find.text('Saved note body'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
