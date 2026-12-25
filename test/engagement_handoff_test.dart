import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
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
import 'package:shared_preferences/shared_preferences.dart';

const _url = 'wss://example.invalid';
NostrEvent _signed(String key, int kind, String content,
        {List<List<String>> tags = const [], int time = 1700000000}) =>
    NostrEvent.sign(
        privateKeyHex: key * 64,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: time);
final _parent = _signed('7', 1, 'External engagement target');
final _me = _signed('1', 1, '').pubkey;
final _profile =
    ProfileMetadata(pubkey: _parent.pubkey, name: 'Author', createdAt: 1);
final _external = [
  _signed('2', 1, 'First external reply', tags: [
    ['e', _parent.id, '', 'reply']
  ]),
  _signed('3', 1, 'Second external reply', tags: [
    ['e', _parent.id, '', 'reply']
  ]),
  _signed('2', 7, '+', tags: [
    ['e', _parent.id]
  ]),
  _signed('2', 1, 'External quote', tags: [
    ['q', _parent.id]
  ]),
];

class _Identity extends IdentityService {
  int generation = 0;
  @override
  int get mutationGeneration => generation;
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: _me, npub: Nip19.npubFromHex(_me));
  @override
  Future<NostrEvent> signEvent(
          {required int kind,
          required String content,
          List<List<String>> tags = const [],
          int? createdAt}) async =>
      _signed('1', kind, content, tags: tags);
}

class _Route extends TorProxyService {
  _Route(SharedPreferences prefs) : super(preferences: prefs);
  int generation = 0;
  @override
  int get routingGeneration => generation;
}

class _Relay extends RelayService {
  List<NostrEvent> threadEvents = [..._external];
  List<NostrEvent> feedEvents = [];
  final published = <NostrEvent>[];
  int feedCalls = 0;
  String status = 'ok';
  Completer<Map<String, String>>? pendingPublish;
  Completer<NoteInteractions>? pendingThread;

  @override
  Future<Map<String, String>> publishEvent(
      NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 5),
      void Function(String relay, String status)? onRelayResult}) async {
    published.add(event);
    if (pendingPublish != null) return pendingPublish!.future;
    return {_url: status};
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
        connectedRelays: const [_url],
        failedRelays: const []);
  }

  @override
  Future<Map<String, NoteEngagement>> fetchNoteEngagement(
          Iterable<String> noteIds, List<String> relays,
          {void Function(Map<String, NoteEngagement> counts)?
              onPartial}) async =>
      tallyNoteEngagement(noteIds: noteIds, verifiedEvents: feedEvents);

  NoteInteractions thread(String id) => buildNoteInteractions(
      targetId: id,
      verifiedEvents: threadEvents,
      profiles: {_parent.pubkey: _profile},
      eventRelays: const {},
      connectedRelays: const [_url],
      failedRelays: const []);

  @override
  Future<NoteInteractions> fetchNoteInteractions(
          String id, List<String> relays) async =>
      pendingThread == null ? thread(id) : await pendingThread!.future;
}

Future<Interactions> _scope(_Relay relay,
    {_Identity? identity,
    String? viewer,
    List<String> relays = const [_url],
    TorProxyService? route}) async {
  final prefs = await SharedPreferences.getInstance();
  final key = identity ?? _Identity();
  return Interactions(
      identityService: key,
      relayService: relay,
      relays: relays,
      preferences: prefs,
      canSign: true,
      torProxyService: route,
      moderationViewer: (
        pubkey: viewer ?? _me,
        loading: false,
        generation: key.mutationGeneration
      ));
}

Finder _button(String type) => find.byWidgetPredicate((w) =>
    w is Tooltip &&
    (type == 'Like'
        ? (w.message?.startsWith('Like') ?? false)
        : (w.message?.startsWith(type) ?? false)));

String? _count(WidgetTester tester, String type, {Finder? within}) {
  final button = within == null
      ? _button(type).first
      : find.descendant(of: within, matching: _button(type)).first;
  final texts = tester.widgetList<Text>(
      find.descendant(of: button, matching: find.byType(Text)));
  return texts.isEmpty ? null : texts.single.data;
}

Future<void> _showHome(WidgetTester tester, Interactions scope) async {
  await tester.pumpWidget(MaterialApp(
      home: InteractionsScope(
    interactions: scope,
    child: Scaffold(
        body: HomeFeedPage(
            relays: const [_url],
            relayService: scope.relayService,
            onOpenRelaySettings: () {},
            loadImages: false,
            refreshToken: 1,
            viewerPubkey: _me)),
  )));
  await tester.pumpAndSettle();
}

Future<void> _showBar(WidgetTester tester, Interactions scope,
    {NostrEvent? target, NoteEngagement? counts}) async {
  await tester.pumpWidget(MaterialApp(
      home: InteractionsScope(
    interactions: scope,
    child: Scaffold(
        body: NoteActionBar(
            event: target ?? _parent,
            profile: _profile,
            loadImages: false,
            engagement: counts)),
  )));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final route in ['body', 'reply icon', 'quote icon']) {
    testWidgets(
        '$route hands external Thread observations back without feed refresh',
        (tester) async {
      final relay = _Relay();
      final scope = await _scope(relay);
      await _showHome(tester, scope);
      expect(_count(tester, 'Replies'), '0');
      final card = tester.element(find.byType(NoteCard));
      final scroll =
          tester.state<ScrollableState>(find.byType(Scrollable).first);
      final offset = scroll.position.pixels;
      if (route == 'body') {
        final body = find
            .descendant(
                of: find.byType(NoteCard), matching: find.byType(InkWell))
            .first;
        tester.widget<InkWell>(body).onTap!();
      } else {
        await tester.tap(_button(route == 'reply icon' ? 'Replies' : 'Quotes'));
      }
      await tester.pumpAndSettle();
      expect(find.byType(ThreadPage), findsOneWidget);
      expect(_count(tester, 'Replies'), '2');
      expect(_count(tester, 'Like'), '1');
      expect(_count(tester, 'Quotes'), '1');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_count(tester, 'Replies'), '2');
      expect(_count(tester, 'Like'), '1');
      expect(_count(tester, 'Quotes'), '1');
      expect(relay.feedCalls, 1);
      expect(relay.published, isEmpty);
      expect(tester.element(find.byType(NoteCard)), same(card));
      expect(scroll.position.pixels, closeTo(offset, 0.01));
      // Recreating the card with the original zero snapshot retains knowledge.
      await tester.pumpWidget(const SizedBox.shrink());
      await _showBar(tester, scope,
          counts: tallyNoteEngagement(
              noteIds: [_parent.id], verifiedEvents: const [])[_parent.id]);
      expect(_count(tester, 'Replies'), '2');
      expect(_count(tester, 'Like'), '1');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'two mounted Home/Profile-style cards update from the same observation',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    await tester.pumpWidget(MaterialApp(
        home: InteractionsScope(
      interactions: scope,
      child: Scaffold(
          body: Column(children: [
        for (final label in ['Home', 'Profile'])
          NoteActionBar(
              key: ValueKey(label),
              event: _parent,
              profile: _profile,
              loadImages: false,
              engagement: tallyNoteEngagement(
                  noteIds: [_parent.id], verifiedEvents: const [])[_parent.id]),
      ])),
    )));
    await tester.pumpAndSettle();
    scope.observeThread(
        scope.engagementScope, _parent.id, relay.thread(_parent.id));
    await tester.pumpAndSettle();
    for (final label in ['Home', 'Profile']) {
      expect(
          _count(tester, 'Replies', within: find.byKey(ValueKey(label))), '2');
      expect(_count(tester, 'Like', within: find.byKey(ValueKey(label))), '1');
      expect(
          _count(tester, 'Quotes', within: find.byKey(ValueKey(label))), '1');
    }
    expect(relay.feedCalls, 0);
    expect(relay.published, isEmpty);
  });

  testWidgets(
      'accepted local reply/quote/like/repost reconcile the first overlapping snapshot',
      (tester) async {
    final relay = _Relay();
    final scope = await _scope(relay);
    await _showBar(tester, scope);
    await scope.reply(_parent, 'Local reply');
    await scope.quote(_parent, 'Local quote');
    await scope.like(_parent);
    await scope.repost(_parent);
    await tester.pumpAndSettle();
    expect(_count(tester, 'Replies'), '1');
    expect(_count(tester, 'Quotes'), '1');
    expect(_count(tester, 'Like'), '1');
    expect(_count(tester, 'Repost'), '1');
    final overlap = tallyNoteEngagement(
        noteIds: [_parent.id],
        verifiedEvents: [...relay.published, ..._external])[_parent.id]!;
    await _showBar(tester, scope, counts: overlap);
    expect(_count(tester, 'Replies'), '3');
    expect(_count(tester, 'Quotes'), '2');
    expect(_count(tester, 'Like'), '2');
    expect(_count(tester, 'Repost'), '1');
    expect(relay.published, hasLength(4));
  });

  testWidgets('own like learned in Thread prevents a duplicate publish',
      (tester) async {
    final relay = _Relay()
      ..threadEvents = [
        _signed('1', 7, '+', tags: [
          ['e', _parent.id]
        ]),
      ];
    final scope = await _scope(relay);
    await _showBar(tester, scope);
    scope.observeThread(
        scope.engagementScope, _parent.id, relay.thread(_parent.id));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    await tester.tap(_button('Like'));
    await tester.pumpAndSettle();
    expect(relay.published, isEmpty);
    expect(_count(tester, 'Like'), '1');
  });

  testWidgets('numeric-only feed snapshot retains proof of our observed like',
      (tester) async {
    final relay = _Relay()
      ..threadEvents = [
        _signed('1', 7, '+', tags: [
          ['e', _parent.id]
        ]),
      ];
    final scope = await _scope(relay);
    scope.observeThread(
        scope.engagementScope, _parent.id, relay.thread(_parent.id));
    await _showBar(tester, scope,
        counts: const NoteEngagement(replies: 0, likes: 5, reposts: 0));
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    expect(_count(tester, 'Like'), '5');
    await tester.tap(_button('Like'));
    await tester.pumpAndSettle();
    expect(relay.published, isEmpty);
  });

  testWidgets(
      'recycled target and new viewer cannot borrow Thread observations',
      (tester) async {
    final relay = _Relay();
    final identity = _Identity();
    final mine = await _scope(relay, identity: identity);
    mine.observeThread(
        mine.engagementScope, _parent.id, relay.thread(_parent.id));
    await _showBar(tester, mine);
    expect(_count(tester, 'Replies'), '2');
    await _showBar(tester, mine, target: _signed('6', 1, 'Different target'));
    expect(_count(tester, 'Replies'), isNull);
    final other = await _scope(relay,
        identity: identity, viewer: _signed('4', 1, '').pubkey);
    await _showBar(tester, other);
    expect(_count(tester, 'Replies'), isNull);
  });

  test('late accepted publication is not attributed across credential mutation',
      () async {
    final relay = _Relay()..pendingPublish = Completer<Map<String, String>>();
    final identity = _Identity();
    final scope = await _scope(relay, identity: identity);
    final old = scope.engagementScope;
    final publication = scope.quote(_parent, 'Pending quote');
    await Future<void>.delayed(Duration.zero);
    identity.generation++;
    relay.pendingPublish!.complete({_url: 'ok'});
    expect(await publication, 1);
    expect(relay.engagementObservations.read(old, _parent.id), isNull);
    final next = await _scope(relay, identity: identity);
    expect(relay.engagementObservations.read(next.engagementScope, _parent.id),
        isNull);
  });

  test(
      'late Thread snapshots reject changed routing, credentials and relay sets',
      () async {
    final relay = _Relay();
    final identity = _Identity();
    final prefs = await SharedPreferences.getInstance();
    final route = _Route(prefs);
    final configured = [_url];
    final scope = await _scope(relay,
        identity: identity, route: route, relays: configured);
    final old = scope.engagementScope;
    route.generation++;
    scope.observeThread(old, _parent.id, relay.thread(_parent.id));
    expect(relay.engagementObservations.read(old, _parent.id), isNull);
    final beforeRelays = scope.engagementScope;
    configured.add('wss://different.invalid');
    scope.observeThread(beforeRelays, _parent.id, relay.thread(_parent.id));
    expect(relay.engagementObservations.read(beforeRelays, _parent.id), isNull);
    final beforeCredentials = scope.engagementScope;
    identity.generation++;
    scope.observeThread(
        beforeCredentials, _parent.id, relay.thread(_parent.id));
    expect(relay.engagementObservations.read(beforeCredentials, _parent.id),
        isNull);
  });

  for (final status in ['rejected', 'timeout']) {
    test('$status publications never enter shared engagement observations',
        () async {
      final relay = _Relay()..status = status;
      final scope = await _scope(relay);
      final actions = <Future<int> Function()>[
        () => scope.reply(_parent, 'Reply'),
        () => scope.quote(_parent, 'Quote'),
        () => scope.like(_parent),
        () => scope.repost(_parent),
      ];
      for (final action in actions) {
        if (status == 'timeout') {
          await expectLater(action(), throwsA(isA<PublishOutcomeUnknown>()));
        } else {
          expect(await action(), 0);
        }
        expect(
            relay.engagementObservations
                .read(scope.engagementScope, _parent.id),
            isNull);
      }
    });
  }
}
