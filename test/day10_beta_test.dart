import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/live_subscription.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/zap_watch.dart';
import 'package:molstr/ui/render/note_actions.dart';
import 'package:molstr/ui/render/note_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

NostrEvent signed(String key, int kind, String text,
        {List<List<String>> tags = const []}) =>
    NostrEvent.sign(
      privateKeyHex: key * 32,
      kind: kind,
      content: text,
      createdAt: 1700000000,
      tags: tags,
    );

class TestIdentity extends IdentityService {
  @override
  Future<NostrEvent> signEvent(
          {required int kind,
          required String content,
          List<List<String>> tags = const [],
          int? createdAt}) async =>
      signed('11', kind, content, tags: tags);
  @override
  Future<Identity?> currentIdentity() async => null;
}

class DelayedRelay extends RelayService {
  final complete = Completer<Map<String, String>>();
  void Function(String relay, String status)? listener;
  @override
  Future<Map<String, String>> publishEvent(
      NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 5),
      void Function(String relay, String status)? onRelayResult}) {
    listener = onRelayResult;
    return complete.future;
  }
}

void main() {
  test('relay duplicate verification does not trust a forged same-ID copy',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final authentic = signed('35', 1, 'legitimate');
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((data) {
        final message = jsonDecode(data as String) as List;
        if (message.first != 'REQ') return;
        final sub = message[1];
        socket.add(jsonEncode(['EVENT', sub, authentic.toJson()]));
        socket.add(jsonEncode([
          'EVENT',
          sub,
          {...authentic.toJson(), 'content': 'forged'}
        ]));
        socket.add(jsonEncode(['EVENT', sub, authentic.toJson()]));
        socket.add(jsonEncode(['EOSE', sub]));
      });
    });
    addTearDown(() async => server.close(force: true));
    final events = await RelayService().fetchEvents({
      'kinds': [1]
    }, [
      'ws://127.0.0.1:${server.port}'
    ]);
    expect(events.map((e) => e.content).toList(), ['legitimate', 'legitimate']);
  });

  test(
      'verified partial zap attribution appears before profile lookup finishes',
      () async {
    final watch = ZapWatch(interval: const Duration(seconds: 30));
    addTearDown(watch.cancelAll);
    final pending = Completer<NoteEngagement?>();
    const partial = NoteEngagement(
        replies: 0,
        likes: 0,
        reposts: 0,
        zapSats: 15,
        zapSenders: [
          ZapSenderInfo(
              pubkey:
                  'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              name: 'npub fallback',
              sats: 15)
        ]);
    watch.watch(
        noteId: 'test',
        baseline: 0,
        fetchTotal: () async => 0,
        fetchEngagement: (onPartial) {
          onPartial(partial);
          return pending.future;
        });
    await Future<void>.delayed(Duration.zero);
    expect(watch.observedFor('test'), 15);
    expect(
        watch.engagementFor('test')?.zapSenders.single.name, 'npub fallback');
    expect(watch.isPending('test'), isTrue);
    pending.complete(partial);
    await Future<void>.delayed(Duration.zero);
    expect(watch.isPending('test'), isFalse);
  });

  test('feed and thread agree on direct replies, nested replies and quotes',
      () {
    final root = signed('11', 1, 'root');
    final reply = signed('22', 1, 'direct', tags: [
      ['e', root.id, '', 'root']
    ]);
    final nested = signed('33', 1, 'nested', tags: [
      ['e', root.id, '', 'root'],
      ['e', reply.id, '', 'reply']
    ]);
    final quote = signed('44', 1, 'quote', tags: [
      ['q', root.id]
    ]);
    final repost = signed('55', 16, '', tags: [
      ['e', root.id]
    ]);
    final events = [reply, nested, quote, repost, repost];
    final counts = tallyNoteEngagement(
        noteIds: [root.id], verifiedEvents: events)[root.id]!;
    final thread = buildNoteInteractions(
        targetId: root.id,
        verifiedEvents: events,
        profiles: {},
        eventRelays: {},
        connectedRelays: [],
        failedRelays: []);
    expect(counts.replies, 1);
    expect(thread.replies.map((e) => e.id), [reply.id]);
    expect(counts.quotes, 1);
    expect(thread.quotes.length, 1);
    expect(counts.reposts, 1);
    expect(thread.reposts.length, 1);
  });
  testWidgets(
      'thread action bar shows separate observed reply, repost, quote and like counts',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: DefaultTabController(
            length: 5,
            child: Scaffold(
                body: NoteActionBar(
              event: signed('11', 1, 'note'),
              profile: null,
              loadImages: false,
              inThread: true,
              engagement: const NoteEngagement(
                  replies: 4, reposts: 5, quotes: 6, likes: 7),
            )))));
    for (final count in ['4', '5', '6', '7']) {
      expect(find.text(count), findsOneWidget);
    }
  });
  testWidgets(
      'untrusted cached zap data is hidden while verification is disabled',
      (tester) async {
    final note = signed('21', 1, 'zapped note');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: NoteCard(
                event: note,
                profile: null,
                provenance: '',
                loadImages: false))));
    expect(find.byType(ZapSenderAvatars), findsNothing);
    ZapWatch.instance.watch(
        noteId: note.id,
        baseline: 0,
        fetchTotal: () async => 0,
        fetchEngagement: (_) async => const NoteEngagement(
                replies: 0,
                likes: 0,
                reposts: 0,
                zapSats: 12,
                zapSenders: [
                  ZapSenderInfo(
                      pubkey:
                          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                      name: 'Zapper',
                      sats: 12)
                ]));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ZapSenderAvatars), findsNothing);
    expect(find.text('12'), findsNothing);
    ZapWatch.instance.cancelAll();
  });
  test(
      'interaction returns after first explicit acceptance while other relays continue',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final relay = DelayedRelay();
    var published = 0;
    final interactions = Interactions(
        identityService: TestIdentity(),
        relayService: relay,
        relays: const ['one', 'two'],
        preferences: prefs,
        canSign: true,
        onPublished: () => published++);
    final future = interactions.like(signed('12', 1, 'target'));
    await Future<void>.delayed(Duration.zero);
    relay.listener!('one', 'ok');
    expect(await future.timeout(const Duration(seconds: 2)), 1);
    expect(relay.complete.isCompleted, isFalse);
    expect(published, 1);
    relay.complete.complete({'one': 'ok', 'two': 'ok'});
    await Future<void>.delayed(Duration.zero);
    expect(published, 1);
  });
  test('a timeout without acceptance reports unknown, not rejection or success',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final relay = DelayedRelay();
    final interactions = Interactions(
        identityService: TestIdentity(),
        relayService: relay,
        relays: const ['one'],
        preferences: prefs,
        canSign: true);
    final future = interactions.reply(signed('13', 1, 'target'), 'hello');
    await Future<void>.delayed(Duration.zero);
    relay.complete.complete({'one': 'timeout'});
    await expectLater(future, throwsA(isA<PublishOutcomeUnknown>()));
  });
  test(
      'live subscription ignores forged same-id event without suppressing valid event',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<NostrEvent>();
    final authentic = signed('34', 1, 'authentic');
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((message) {
        final request = jsonDecode(message as String) as List;
        if (request.first != 'REQ') return;
        final sub = request[1];
        socket.add(jsonEncode([
          'EVENT',
          sub,
          {...authentic.toJson(), 'content': 'forged'}
        ]));
        socket.add(jsonEncode(['EVENT', sub, authentic.toJson()]));
      });
    });
    final live = LiveSubscription(
        relays: ['ws://127.0.0.1:${server.port}'],
        filter: const {},
        onEvent: (event, _) {
          if (!accepted.isCompleted) accepted.complete(event);
        });
    live.start();
    addTearDown(() async {
      live.close();
      await server.close(force: true);
    });
    expect((await accepted.future.timeout(const Duration(seconds: 5))).content,
        'authentic');
  });
}
