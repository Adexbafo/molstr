import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/ui/render/note_actions.dart';
import 'package:molstr/ui/render/note_card.dart';
import 'package:molstr/ui/render/thread_page.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _relayUrl = 'wss://example.invalid';
String _key(String byte) => List.filled(32, byte).join();
NostrEvent _signed(String byte, int kind, String content,
        {List<List<String>> tags = const []}) =>
    NostrEvent.sign(
      privateKeyHex: _key(byte),
      kind: kind,
      content: content,
      tags: tags,
      createdAt: 1700000000,
    );
final _parent = _signed('77', 1, 'Parent note body');
final _me = _signed('11', 1, '').pubkey;
final _profile = ProfileMetadata(
    pubkey: _parent.pubkey, name: 'Parent author', createdAt: 1);

class _Identity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _me, npub: Nip19.npubFromHex(_me));
  @override
  Future<NostrEvent> signEvent(
          {required int kind,
          required String content,
          List<List<String>> tags = const [],
          int? createdAt}) async =>
      _signed('11', kind, content, tags: tags);
}

class _Relay extends RelayService {
  final published = <NostrEvent>[];
  String status = 'ok';
  int feedCalls = 0;
  @override
  Future<Map<String, String>> publishEvent(
      NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 5),
      void Function(String relay, String status)? onRelayResult}) async {
    if (status == 'ok') published.add(event);
    return {_relayUrl: status};
  }

  @override
  Future<FeedResult> fetchFeed(List<String> relays,
      {int limit = 20,
      List<String>? authors,
      void Function(String status)? onStatus}) async {
    feedCalls++;
    return FeedResult(
        notes: [_parent],
        profiles: {_parent.pubkey: _profile},
        noteRelays: const {},
        connectedRelays: const [_relayUrl],
        failedRelays: const []);
  }

  @override
  Future<Map<String, NoteEngagement>> fetchNoteEngagement(
          Iterable<String> noteIds, List<String> relays,
          {void Function(Map<String, NoteEngagement> counts)?
              onPartial}) async =>
      tallyNoteEngagement(noteIds: noteIds, verifiedEvents: published);
  @override
  Future<NoteInteractions> fetchNoteInteractions(
          String id, List<String> relays) async =>
      NoteInteractions(
          replies: published
              .where((event) =>
                  event.kind == 1 && directReplyTarget(event.tags) == id)
              .toList(),
          quotes: const [],
          likes: const [],
          reposts: const [],
          profiles: {_parent.pubkey: _profile},
          eventRelays: const {},
          connectedRelays: const [_relayUrl],
          failedRelays: const []);
}

Future<Interactions> _scope(_Relay relay, {String? viewer}) async {
  final prefs = await SharedPreferences.getInstance();
  final identity = _Identity();
  return Interactions(
      identityService: identity,
      relayService: relay,
      relays: const [_relayUrl],
      preferences: prefs,
      canSign: true,
      moderationViewer: (
        pubkey: viewer ?? _me,
        loading: false,
        generation: identity.mutationGeneration
      ));
}

Finder _replyButton() =>
    find.byTooltip('Replies & interactions (observed on your relays)');
String? _count(WidgetTester tester) {
  final texts = tester.widgetList<Text>(
      find.descendant(of: _replyButton().first, matching: find.byType(Text)));
  return texts.isEmpty ? null : texts.single.data;
}

Future<void> _showHome(WidgetTester tester, Interactions scope) async {
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper),
    home: InteractionsScope(
        interactions: scope,
        child: Scaffold(
          body: HomeFeedPage(
              relays: const [_relayUrl],
              relayService: scope.relayService,
              onOpenRelaySettings: () {},
              loadImages: false,
              refreshToken: 1,
              viewerPubkey: _me),
        )),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final route in ['body', 'reply button']) {
    testWidgets(
        '$route route updates Home reply count without reloading its feed',
        (tester) async {
      final relay = _Relay();
      final scope = await _scope(relay);
      await _showHome(tester, scope);
      expect(_count(tester), '0');
      final cardElement = tester.element(find.byType(NoteCard));
      final scrollable =
          tester.state<ScrollableState>(find.byType(Scrollable).first);
      final oldOffset = scrollable.position.pixels;
      if (route == 'body') {
        // Invoke the outer card body tap callback (not the author/link controls).
        final body = find
            .descendant(
                of: find.byType(NoteCard), matching: find.byType(InkWell))
            .first;
        tester.widget<InkWell>(body).onTap!();
      } else {
        await tester.tap(_replyButton());
      }
      await tester.pumpAndSettle();
      expect(find.byType(ThreadPage), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'A new reply');
      await tester.tap(find.widgetWithText(FilledButton, 'Reply'));
      await tester.pumpAndSettle();
      expect(relay.acceptedReplies.length, 1);
      expect(_count(tester), '1');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_count(tester), '1');
      expect(relay.feedCalls, 1);
      expect(tester.element(find.byType(NoteCard)), same(cardElement));
      expect(scrollable.position.pixels, closeTo(oldOffset, 0.01));
      // A subsequent relay count containing the same reply must not double it.
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
      expect(_count(tester), '1');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('accepted IDs survive card recycling and scope recreation',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    await _showHome(tester, scope);
    await scope.reply(_parent, 'Reply outside the card callback');
    await tester.pumpAndSettle();
    expect(_count(tester), '1');
    await tester.pumpWidget(const SizedBox.shrink());
    // New scope, same relay service, no route-local scalar delta.
    await _showHome(tester, await _scope(relay));
    expect(_count(tester), '1');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'numeric-only snapshot uses a lower bound without guessing overlap',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    await scope.reply(_parent, 'Already accepted');
    await tester.pumpWidget(MaterialApp(
        home: InteractionsScope(
      interactions: scope,
      child: Scaffold(
          body: NoteActionBar(
              event: _parent,
              profile: _profile,
              loadImages: false,
              engagement:
                  const NoteEngagement(replies: 1, likes: 0, reposts: 0))),
    )));
    await tester.pumpAndSettle();
    expect(_count(tester), '1');
  });

  testWidgets(
      'first reply snapshot reconciles local IDs without arithmetic guessing',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    await scope.reply(_parent, 'Accepted before the first count snapshot');
    Future<void> show(NoteEngagement? counts) async {
      await tester.pumpWidget(MaterialApp(
          home: InteractionsScope(
        interactions: scope,
        child: Scaffold(
            body: NoteActionBar(
                event: _parent,
                profile: _profile,
                loadImages: false,
                engagement: counts)),
      )));
      await tester.pumpAndSettle();
    }

    await show(null);
    expect(_count(tester), '1');
    await show(NoteEngagement(
        replies: 1,
        replyEventIds: {relay.published.single.id},
        likes: 0,
        reposts: 0));
    expect(_count(tester), '1');
    await show(const NoteEngagement(
        replies: 1, replyEventIds: {'another-reply'}, likes: 0, reposts: 0));
    expect(_count(tester), '2');
  });

  test(
      'rejected or unconfirmed publication creates no accepted reply observation',
      () async {
    final relay = _Relay()..status = 'rejected';
    final scope = await _scope(relay);
    expect(await scope.reply(_parent, 'Rejected'), 0);
    expect(relay.acceptedReplies.length, 0);
    relay.status = 'timeout';
    await expectLater(scope.reply(_parent, 'Unconfirmed'),
        throwsA(isA<PublishOutcomeUnknown>()));
    expect(relay.acceptedReplies.length, 0);
  });

  testWidgets('another viewer does not borrow local accepted replies',
      (tester) async {
    final relay = _Relay();
    final mine = await _scope(relay);
    await mine.reply(_parent, 'My reply');
    final other = await _scope(relay, viewer: _signed('22', 1, '').pubkey);
    await tester.pumpWidget(MaterialApp(
        home: InteractionsScope(
      interactions: other,
      child: Scaffold(
          body: NoteActionBar(
              event: _parent,
              profile: _profile,
              loadImages: false,
              engagement: const NoteEngagement(
                  replies: 0, replyEventIds: {}, likes: 0, reposts: 0))),
    )));
    await tester.pumpAndSettle();
    expect(_count(tester), '0');
  });
}
