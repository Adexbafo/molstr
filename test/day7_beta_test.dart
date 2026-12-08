import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/reply_spam.dart';
import 'package:molstr/ui/render/thread_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

NostrEvent event(String id, int time, String text, {String? parent}) =>
    NostrEvent(
      id: id * 64,
      pubkey: 'a' * 64,
      createdAt: time,
      kind: 1,
      tags: parent == null
          ? []
          : [
              ['e', parent]
            ],
      content: text,
      sig: '0' * 128,
    );

class ThreadRelay extends RelayService {
  ThreadRelay(this.data);
  final NoteInteractions data;
  @override
  Future<NoteInteractions> fetchNoteInteractions(
          String id, List<String> relays) async =>
      data;
}

void main() {
  test('likely spam needs link, incentive and action, not any one signal', () {
    expect(
        isLikelyReplySpam(
            '⚡ Claim your SOL Bonus! Verify activity https://example.com'),
        isTrue);
    expect(
        isLikelyReplySpam(
            'ETH reward alert: see if you are eligible https://example.com'),
        isTrue);
    expect(isLikelyReplySpam('Thanks for your reply https://example.com'),
        isFalse);
    expect(isLikelyReplySpam('Claim your reward when we meet'), isFalse);
    expect(isLikelyReplySpam('I read about bonus points https://example.com'),
        isFalse);
    expect(
        isLikelyReplySpam('verify this article https://example.com'), isFalse);
  });
  test('interaction replies sort newest first, with deterministic ties', () {
    final root = event('0', 1, 'root');
    final old = event('1', 2, 'old', parent: root.id);
    final latest = event('2', 4, 'latest', parent: root.id);
    final tie = event('3', 4, 'tie', parent: root.id);
    final data = buildNoteInteractions(
        targetId: root.id,
        verifiedEvents: [old, tie, latest],
        profiles: {},
        eventRelays: {},
        connectedRelays: [],
        failedRelays: []);
    expect(data.replies.map((e) => e.content), ['latest', 'tie', 'old']);
  });
  testWidgets('thread shows newest replies and lets user review hidden spam',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final root = event('0', 1, 'parent note');
    final old = event('1', 2, 'Older helpful reply', parent: root.id);
    final latest = event('2', 4, 'Newest helpful reply', parent: root.id);
    final spam =
        event('3', 3, 'Claim your bonus https://example.com', parent: root.id);
    // Feed deliberately unsorted to verify the page, not only the relay parser.
    final data = NoteInteractions(
        replies: [old, spam, latest],
        quotes: [],
        likes: [],
        reposts: [],
        profiles: {},
        eventRelays: {},
        connectedRelays: [],
        failedRelays: []);
    final interactions = Interactions(
        identityService: IdentityService(),
        relayService: ThreadRelay(data),
        relays: [],
        preferences: prefs,
        canSign: false);
    await tester.pumpWidget(MaterialApp(
        home: ThreadPage(
            parent: root,
            parentProfile: ProfileMetadata(
                pubkey: root.pubkey, createdAt: 1, name: 'Parent'),
            interactions: interactions,
            loadImages: false)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('1 hidden'), findsOneWidget);
    expect(find.textContaining('Claim your bonus'), findsNothing);
    final newer = find.textContaining('Newest helpful reply');
    final older = find.textContaining('Older helpful reply');
    expect(newer, findsOneWidget);
    expect(older, findsOneWidget);
    expect(tester.getTopLeft(newer).dy, lessThan(tester.getTopLeft(older).dy));
    await tester.tap(find.text('Hide likely spam'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('Claim your bonus'), findsOneWidget);
    expect(find.textContaining('Showing all'), findsOneWidget);
  });
  testWidgets('complete MIT license is bundled for offline access',
      (tester) async {
    final license = await rootBundle.loadString('LICENSE.md');
    expect(license, contains('Copyright (c) 2026 Adexbafo'));
    expect(license, contains('THE SOFTWARE IS PROVIDED "AS IS"'));
  });
  testWidgets('long thread header and spam filter fit a short phone viewport',
      (tester) async {
    tester.view.physicalSize = const Size(320, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final root = event('0', 1, List.filled(50, 'long parent note').join(' '));
    final data = NoteInteractions(
        replies: [],
        quotes: [],
        likes: [],
        reposts: [],
        profiles: {},
        eventRelays: {},
        connectedRelays: [],
        failedRelays: []);
    final interactions = Interactions(
        identityService: IdentityService(),
        relayService: ThreadRelay(data),
        relays: [],
        preferences: prefs,
        canSign: false);
    await tester.pumpWidget(MaterialApp(
        home: ThreadPage(
            parent: root,
            parentProfile: ProfileMetadata(
                pubkey: root.pubkey, createdAt: 1, name: 'Parent'),
            interactions: interactions,
            loadImages: false)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(NestedScrollView), const Offset(0, -900));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  });
}
