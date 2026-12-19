import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/home/home_feed_page.dart';

class _Relay extends RelayService {
  int queries = 0;
  @override
  Future<FeedResult> fetchFeed(List<String> relays,
      {int limit = 20,
      List<String>? authors,
      void Function(String status)? onStatus}) async {
    queries++;
    return const FeedResult(
        notes: [],
        profiles: {},
        noteRelays: {},
        connectedRelays: [],
        failedRelays: []);
  }
}

void main() {
  testWidgets(
      'Home explains MolStr manual connection without claiming zero app networking',
      (tester) async {
    final relay = _Relay();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: HomeFeedPage(
                relayService: relay,
                relays: const ['wss://example.invalid'],
                onOpenRelaySettings: () {},
                loadImages: false,
                refreshToken: 0))));
    await tester.pumpAndSettle();
    expect(find.text('Connect MolStr to your relays'), findsOneWidget);
    expect(
        find.textContaining(
            'MolStr does not connect your Home feed automatically.'),
        findsOneWidget);
    expect(find.textContaining('Other features may connect independently.'),
        findsOneWidget);
    expect(find.text('Connect & load recent notes'), findsOneWidget);
    expect(relay.queries, 0);
  });
}
