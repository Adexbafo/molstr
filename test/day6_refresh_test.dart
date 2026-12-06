import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/features/profile/profile_page.dart';

const _result = FeedResult(
    notes: [],
    profiles: {},
    noteRelays: {},
    connectedRelays: ['wss://example.test'],
    failedRelays: []);

class _Relay extends RelayService {
  final requests = <Completer<FeedResult>>[];
  @override
  Future<FeedResult> fetchFeed(List<String> relays,
      {int limit = 20,
      void Function(String)? onStatus,
      List<String>? authors}) {
    final c = Completer<FeedResult>();
    requests.add(c);
    return c.future;
  }

  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays,
          {Duration timeout = const Duration(seconds: 6)}) async =>
      const RelayQueryResult(events: [], respondingRelays: 1);
}

void main() {
  testWidgets('profile queues one refresh when actions arrive during a load',
      (tester) async {
    final relay = _Relay();
    final pubkey = 'a' * 64;
    final identity = Identity(pubkey: pubkey, npub: Nip19.npubFromHex(pubkey));
    Widget page(int token) => MaterialApp(
        home: Scaffold(
            body: ProfilePage(
                identity: identity,
                identityService: IdentityService(),
                relayService: relay,
                relays: const ['wss://example.test'],
                loadImages: false,
                onRemoveIdentity: () {},
                onAccountsChanged: () {},
                refreshToken: token)));
    await tester.pumpWidget(page(0));
    expect(relay.requests.length, 1);
    await tester.pumpWidget(page(1));
    await tester.pumpWidget(page(2));
    expect(relay.requests.length, 1);
    relay.requests[0].complete(_result);
    await tester.pump();
    await tester.pump();
    expect(relay.requests.length, 2);
    relay.requests[1].complete(_result);
    await tester.pumpAndSettle();
    expect(relay.requests.length, 2);
  });
  testWidgets(
      'home loads on action, not on opening, and coalesces while loading',
      (tester) async {
    final relay = _Relay();
    Widget page(int token) => MaterialApp(
        home: Scaffold(
            body: HomeFeedPage(
                relayService: relay,
                relays: const ['wss://example.test'],
                onOpenRelaySettings: () {},
                loadImages: false,
                refreshToken: token)));
    await tester.pumpWidget(page(0));
    await tester.pump();
    expect(relay.requests, isEmpty);
    await tester.pumpWidget(page(1));
    await tester.pump();
    expect(relay.requests.length, 1);
    await tester.pumpWidget(page(2));
    await tester.pumpWidget(page(3));
    relay.requests[0].complete(_result);
    await tester.pump();
    await tester.pump();
    expect(relay.requests.length, 2);
    relay.requests[1].complete(_result);
    await tester.pumpAndSettle();
    expect(relay.requests.length, 2);
  });
}
