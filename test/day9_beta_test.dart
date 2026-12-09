import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/poll_results.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/composer/note_composer_page.dart';
import 'package:molstr/features/notifications/notifications_page.dart';
import 'package:molstr/ui/render/note_text.dart';
import 'package:molstr/ui/render/poll_card.dart';
import 'package:molstr/ui/render/thread_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

NostrEvent event(String id, int kind, String content,
        {String author = 'a',
        int time = 1,
        List<List<String>> tags = const []}) =>
    NostrEvent(
      id: id * 64,
      pubkey: author * 64,
      createdAt: time,
      kind: kind,
      tags: tags,
      content: content,
      sig: '0' * 128,
    );

class FakeIdentity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async => null;
}

class FakeRelay extends RelayService {
  final Map<String, NostrEvent> events = {};
  List<String> vote = [];
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      RelayQueryResult(events: [
        for (final id in (filter['ids'] as List? ?? []))
          if (events[id] != null) events[id]!
      ], respondingRelays: 1);
  @override
  Future<NoteInteractions> fetchNoteInteractions(
          String id, List<String> relays) async =>
      NoteInteractions(
          replies: [],
          quotes: [],
          likes: [],
          reposts: [],
          profiles: {},
          eventRelays: {},
          connectedRelays: [],
          failedRelays: []);
  @override
  Future<PollResults> fetchPollResults(String id, List<String> relays,
          {String? myPubkey}) async =>
      PollResults(
          optionCounts: const {},
          voterCount: 0,
          myResponses: vote,
          voters: const []);
}

class FakeInteractions extends Interactions {
  FakeInteractions(FakeRelay relay, SharedPreferences prefs)
      : super(
            identityService: FakeIdentity(),
            relayService: relay,
            relays: const [],
            preferences: prefs,
            canSign: true);
  @override
  Future<int> votePoll(NostrEvent poll, List<String> responseCodes) async {
    (relayService as FakeRelay).vote = List.of(responseCodes);
    return 1;
  }
}

void main() {
  test('contact list updates collapse per author; distinct events remain', () {
    final older = event('1', 3, '', time: 1);
    final newer = event('2', 3, '', time: 2);
    final other = event('3', 3, '', author: 'b');
    final like1 = event('4', 7, '', time: 3);
    final like2 = event('5', 7, '', time: 4);
    final result = collapseNotifications(
        [older, newer, newer, other, like1, like1, like2], 'c' * 64);
    expect(result.map((e) => e.id), [like2.id, like1.id, newer.id, other.id]);
  });
  test(
      'reply parent prefers reply marker over root and ignores mention markers',
      () {
    final tags = [
      ['e', 'root', '', 'root'],
      ['e', 'parent', '', 'reply'],
      ['e', 'mention', '', 'mention']
    ];
    expect(directReplyTarget(tags), 'parent');
  });
  testWidgets('poll thread exposes options and can publish a vote',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final relay = FakeRelay();
    final prefs = await SharedPreferences.getInstance();
    final poll = event('1', 1068, 'Choose?', tags: [
      ['option', '0', 'First'],
      ['option', '1', 'Second'],
      ['polltype', 'singlechoice']
    ]);
    await tester.pumpWidget(MaterialApp(
        home: ThreadPage(
            parent: poll,
            parentProfile: ProfileMetadata(
                pubkey: poll.pubkey, createdAt: 1, name: 'Author'),
            interactions: FakeInteractions(relay, prefs),
            loadImages: false)));
    await tester.pumpAndSettle();
    expect(find.byType(PollCard), findsOneWidget);
    expect(find.text('First'), findsOneWidget);
    await tester.tap(find.text('Second'));
    await tester.tap(find.text('Vote'));
    await tester.pumpAndSettle();
    expect(relay.vote, ['1']);
    expect(find.text('Change vote'), findsOneWidget);
  });
  testWidgets('reply context shows parent and falls back safely when absent',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final relay = FakeRelay();
    final parent = event('1', 1, 'Parent text');
    final reply = event('2', 1, 'Reply text', tags: [
      ['e', parent.id, '', 'reply']
    ]);
    relay.events[parent.id] = parent;
    Future<void> show() async {
      await tester.pumpWidget(MaterialApp(
          home: ThreadPage(
              parent: reply,
              parentProfile: ProfileMetadata(
                  pubkey: reply.pubkey, createdAt: 1, name: 'Author'),
              interactions: FakeInteractions(relay, prefs),
              loadImages: false,
              showReplyContext: true)));
      await tester.pumpAndSettle();
    }

    await show();
    expect(find.textContaining('Parent text'), findsOneWidget);
    expect(find.textContaining('Reply text'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    relay.events.clear();
    await show();
    expect(
        find.text('Parent note unavailable on your relays.'), findsOneWidget);
    expect(find.textContaining('Reply text'), findsOneWidget);
  });
  testWidgets(
      'links are selectable, tappable and do not split URL fragments as hashtags',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: NoteText(
                content:
                    'See https://example.com/a#section, #nostr https://example.com/pic.png',
                loadImages: false))));
    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    final spans = text.textSpan!.children!;
    final link = spans
        .whereType<TextSpan>()
        .firstWhere((s) => s.text == 'https://example.com/a#section');
    expect(link.recognizer, isA<TapGestureRecognizer>());
    expect(spans.whereType<TextSpan>().any((s) => s.text == '#nostr'), isTrue);
    expect(find.text('Tap to load external media'), findsOneWidget);
  });
  testWidgets('poll preview includes options and settings', (tester) async {
    tester.view.physicalSize = const Size(1200, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: NoteComposerPage(
            identityService: FakeIdentity(),
            relayService: FakeRelay(),
            relays: const [])));
    await tester.tap(find.text('Poll'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'A question?');
    await tester.enterText(find.widgetWithText(TextField, 'Option 1'), 'Red');
    await tester.enterText(find.widgetWithText(TextField, 'Option 2'), 'Blue');
    await tester.tap(find.byTooltip('Preview'));
    await tester.pumpAndSettle();
    expect(find.text('Red'), findsOneWidget);
    expect(find.text('Blue'), findsOneWidget);
    expect(find.text('Single choice'), findsOneWidget);
    expect(find.text('Duration: 24 hours from publication'), findsOneWidget);
  });
}
