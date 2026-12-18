import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/notifications/notifications_page.dart';
import 'package:molstr/ui/render/note_card.dart';
import 'package:molstr/ui/render/thread_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

NostrEvent _note(String key, String text,
        {List<List<String>> tags = const []}) =>
    NostrEvent.sign(
        privateKeyHex: key * 64,
        kind: 1,
        content: text,
        tags: tags,
        createdAt: 1700000000);
final _me = _note('1', '').pubkey;
final _mention = _note('2', 'Visible mention content', tags: [
  ['p', _me]
]);

class _Identity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _me, npub: Nip19.npubFromHex(_me));
}

class _Relay extends RelayService {
  bool failParent = false;
  List<NostrEvent> replies = [];
  List<NostrEvent> returned = [];
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    if (filter.containsKey('ids')) {
      if (failParent) throw StateError('Unavailable');
      return RelayQueryResult(events: returned, respondingRelays: 1);
    }
    final kinds = filter['kinds'] as List?;
    return RelayQueryResult(
        events: kinds?.contains(1) == true ? [_mention] : [],
        respondingRelays: 1);
  }

  @override
  Future<NoteInteractions> fetchNoteInteractions(
          String id, List<String> relays) async =>
      buildNoteInteractions(
          targetId: id,
          verifiedEvents: replies,
          profiles: const {},
          eventRelays: const {},
          connectedRelays: const [],
          failedRelays: const []);
}

Future<Interactions> _scope(_Relay relay) async {
  final prefs = await SharedPreferences.getInstance();
  final identity = _Identity();
  return Interactions(
      identityService: identity,
      relayService: relay,
      relays: const ['wss://example.invalid'],
      preferences: prefs,
      canSign: false,
      moderationViewer: (
        pubkey: _me,
        loading: false,
        generation: identity.mutationGeneration
      ));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('p-only mention resolves to the already-known mentioning note',
      () async {
    final relay = _Relay()..failParent = true;
    final result = await resolveNotificationTarget(_mention,
        relayService: relay, relays: const ['wss://example.invalid']);
    expect(result, same(_mention));
  });

  test('failed or wrong-ID parent lookup retains the known reply', () async {
    final relay = _Relay()..failParent = true;
    final reply = _note('2', 'Known reply', tags: [
      ['e', 'a' * 64, '', 'reply']
    ]);
    expect(
        await resolveNotificationTarget(reply,
            relayService: relay, relays: const []),
        same(reply));
    relay.failParent = false;
    relay.returned = [_note('3', 'Unrelated')];
    expect(
        await resolveNotificationTarget(reply,
            relayService: relay, relays: const []),
        same(reply));
  });

  testWidgets('tapping @ notification displays its text despite zero replies',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    await tester.pumpWidget(MaterialApp(
        home: InteractionsScope(
            interactions: scope,
            child: Scaffold(
                body: NotificationsPage(
                    relayService: relay,
                    relays: const ['wss://example.invalid'],
                    pubkey: _me,
                    loadImages: false)))));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.alternate_email));
    await tester.pumpAndSettle();
    expect(find.byType(ThreadPage), findsOneWidget);
    final body = find.text('Visible mention content', findRichText: true);
    expect(body, findsWidgets);
    final rect = tester.getRect(find.byType(NoteCard).first);
    expect(rect.bottom, greaterThan(kToolbarHeight));
    expect(rect.top, lessThan(200));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'new Thread does not inherit a previous Thread header scroll offset',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    final bucket = PageStorageBucket();
    Future<void> show(NostrEvent note) async {
      await tester.pumpWidget(MaterialApp(
          home: PageStorage(
              bucket: bucket,
              child: ThreadPage(
                  key: ValueKey(note.id),
                  parent: note,
                  parentProfile: null,
                  interactions: scope,
                  loadImages: false))));
      await tester.pumpAndSettle();
    }

    await show(_note('3', List.filled(30, 'Long previous note').join('\n')));
    final previous = tester
        .widget<NestedScrollView>(find.byType(NestedScrollView))
        .controller!;
    previous.jumpTo(400);
    await tester.pumpAndSettle();
    await show(_mention);
    final current = tester
        .widget<NestedScrollView>(find.byType(NestedScrollView))
        .controller!;
    expect(current.keepScrollOffset, isFalse);
    expect(current.offset, 0);
    expect(tester.getRect(find.byType(NoteCard).first).top, lessThan(200));
    current.jumpTo(100);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show original note'));
    await tester.pumpAndSettle();
    expect(current.offset, 0);
  });

  testWidgets(
      'Show original note resets both the scrolled interaction list and header',
      (tester) async {
    final relay = _Relay()
      ..replies = [
        for (var i = 0; i < 35; i++)
          _note('2', 'Reply number $i with distinct content.', tags: [
            ['e', _mention.id, '', 'root'],
            ['e', _mention.id, '', 'reply']
          ])
      ];
    final scope = await _scope(relay);
    await tester.pumpWidget(MaterialApp(
        home: ThreadPage(
            parent: _mention,
            parentProfile: null,
            interactions: scope,
            loadImages: false)));
    await tester.pumpAndSettle();
    final nested =
        tester.state<NestedScrollViewState>(find.byType(NestedScrollView));
    nested.outerController
        .jumpTo(nested.outerController.position.maxScrollExtent);
    await tester.pump();
    for (final position in nested.innerController.positions) {
      position.jumpTo(300);
    }
    await tester.pumpAndSettle();
    expect(nested.innerController.positions.any((p) => p.pixels > 0), isTrue);
    await tester.tap(find.byTooltip('Show original note'));
    await tester.pumpAndSettle();
    expect(nested.outerController.offset, 0);
    expect(
        nested.innerController.positions
            .every((p) => p.pixels == p.minScrollExtent),
        isTrue);
    expect(tester.getRect(find.byType(NoteCard).first).top, lessThan(200));
  });

  testWidgets(
      'blocked Thread parent has an explanation without revealing content',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    await scope.preferences
        .setStringList('molstr.blocks.v1.$_me', [_mention.pubkey]);
    await tester.pumpWidget(MaterialApp(
        home: ThreadPage(
            parent: _mention,
            parentProfile: null,
            interactions: scope,
            loadImages: false)));
    await tester.pumpAndSettle();
    expect(
        find.text('Note hidden by your moderation settings.'), findsOneWidget);
    expect(
        find.text('Visible mention content', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
