import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/ui/render/article_card.dart';
import 'package:molstr/ui/theme/app_theme.dart';

const _relay = 'wss://example.invalid';

// UI fixtures only; no network ingress or signature validation is exercised.
NostrEvent _article(int id, int time) => NostrEvent(
      id: id.toRadixString(16).padLeft(64, '0'),
      pubkey: '1'.padLeft(64, '0'),
      createdAt: time,
      kind: 30023,
      tags: [
        ['d', '$id'],
        ['title', 'Article $id'],
      ],
      content: 'Inert fixture',
      sig: ''.padLeft(128, '0'),
    );

FeedResult _feed(List<NostrEvent> articles, {bool connected = true}) =>
    FeedResult(
      notes: const [],
      articles: articles,
      profiles: const {},
      noteRelays: const {},
      connectedRelays: connected ? const [_relay] : const [],
      failedRelays: connected ? const [] : const [_relay],
    );

class _Relay extends RelayService {
  _Relay(FeedResult initial) : response = Future.value(initial);
  Future<FeedResult> response;

  @override
  Future<FeedResult> fetchFeed(
    List<String> relays, {
    int limit = 20,
    List<String>? authors,
    void Function(String status)? onStatus,
  }) =>
      response;
}

Future<void> _show(WidgetTester tester, _Relay relay, int token) async {
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper),
    home: Scaffold(
      body: HomeFeedPage(
        relays: const [_relay],
        relayService: relay,
        onOpenRelaySettings: () {},
        loadImages: false,
        refreshToken: token,
      ),
    ),
  ));
  await tester.pump();
}

Finder _card(int id) => find.byWidgetPredicate(
      (widget) => widget is ArticleCard && widget.article.d == '$id',
    );

void main() {
  testWidgets('same-second events have stable order across relay responses',
      (tester) async {
    final a = _article(1, 100);
    final b = _article(2, 100);
    final relay = _Relay(_feed([b, a]));
    await _show(tester, relay, 1);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_card(1)).dy,
        lessThan(tester.getTopLeft(_card(2)).dy));

    relay.response = Future.value(_feed([a, b]));
    await _show(tester, relay, 2);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_card(1)).dy,
        lessThan(tester.getTopLeft(_card(2)).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('direct list child keys retain card elements when order changes',
      (tester) async {
    final a = _article(1, 100);
    final b = _article(2, 99);
    final relay = _Relay(_feed([a, b]));
    await _show(tester, relay, 1);
    await tester.pumpAndSettle();
    final element = tester.element(_card(1));

    // Insert a newer article ahead of existing entries.
    relay.response = Future.value(_feed([_article(3, 101), a, b]));
    await _show(tester, relay, 2);
    await tester.pumpAndSettle();
    expect(tester.element(_card(1)), same(element));
    expect(tester.takeException(), isNull);
  });

  testWidgets('pending and failed refresh keep existing feed mounted',
      (tester) async {
    final relay = _Relay(_feed([_article(1, 100)]));
    await _show(tester, relay, 1);
    await tester.pumpAndSettle();
    final element = tester.element(_card(1));
    final pending = Completer<FeedResult>();
    relay.response = pending.future;
    await _show(tester, relay, 2);
    expect(tester.element(_card(1)), same(element));

    pending.complete(_feed([], connected: false));
    await tester.pumpAndSettle();
    expect(tester.element(_card(1)), same(element));
    expect(find.text('Refresh failed. Keeping the previously loaded feed.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed refresh preserves scrolled list position',
      (tester) async {
    final relay = _Relay(_feed([
      for (var i = 1; i <= 20; i++) _article(i, 100 - i),
    ]));
    await _show(tester, relay, 1);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    final scrollable =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    final offset = scrollable.position.pixels;
    expect(offset, greaterThan(0));

    relay.response = Future.value(_feed([], connected: false));
    await _show(tester, relay, 2);
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, closeTo(offset, 0.01));
    expect(tester.takeException(), isNull);
  });
}
