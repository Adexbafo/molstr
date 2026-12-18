import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/discover/discover_page.dart';

NostrEvent _note(String content, {List<List<String>> tags = const []}) =>
    NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: content,
        tags: tags,
        createdAt: 1700000000);
RelayQueryResult _result(String tag) =>
    RelayQueryResult(events: [_note('Hello #$tag')], respondingRelays: 1);

class _Relay extends RelayService {
  final replies = <Future<RelayQueryResult> Function()>[];
  final calls = <List<String>>[];
  @override
  Future<RelayQueryResult> queryTrendingEvents(List<String> relays) =>
      queryEvents({
        'kinds': [1],
        'limit': 24
      }, relays);

  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    calls.add([...relays]);
    return replies.isEmpty ? _result('nostr') : await replies.removeAt(0)();
  }
}

Future<void> _show(WidgetTester tester, _Relay relay,
        {bool active = true,
        TargetPlatform platform = TargetPlatform.linux,
        List<String> relays = const ['wss://example.invalid']}) =>
    tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform),
        home: Scaffold(
            body: DiscoverPage(
                relayService: relay,
                relays: relays,
                active: active,
                loadImages: false))));

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    testWidgets(
        '$platform loads trending on first visible entry, not while hidden',
        (tester) async {
      final relay = _Relay();
      await _show(tester, relay, active: false, platform: platform);
      await tester.pumpAndSettle();
      expect(relay.calls, isEmpty);
      await _show(tester, relay, platform: platform);
      await tester.pumpAndSettle();
      expect(find.text('#nostr · 1'), findsOneWidget);
      expect(relay.calls, hasLength(1));
      await _show(tester, relay, active: false, platform: platform);
      await _show(tester, relay, platform: platform);
      await tester.pumpAndSettle();
      expect(relay.calls, hasLength(1));
    });
  }

  testWidgets('exception stops spinner and explicit refresh can recover',
      (tester) async {
    final relay = _Relay()
      ..replies.add(() async => throw StateError('Offline'));
    await _show(tester, relay);
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not load trending hashtags.'),
        findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Refresh trending'));
    await tester.pumpAndSettle();
    expect(find.text('#nostr · 1'), findsOneWidget);
    expect(relay.calls, hasLength(2));
  });

  testWidgets(
      'empty initial result retries on tab re-entry without a manual refresh',
      (tester) async {
    final relay = _Relay()
      ..replies.add(
          () async => const RelayQueryResult(events: [], respondingRelays: 1));
    await _show(tester, relay);
    await tester.pumpAndSettle();
    expect(
        find.text('No hashtags observed on your relays yet.'), findsOneWidget);
    await _show(tester, relay, active: false);
    await _show(tester, relay);
    await tester.pumpAndSettle();
    expect(find.text('#nostr · 1'), findsOneWidget);
  });

  testWidgets(
      'late older lookup cannot overwrite a changed relay configuration',
      (tester) async {
    final pending = Completer<RelayQueryResult>();
    final relay = _Relay()..replies.add(() => pending.future);
    await _show(tester, relay);
    await tester.pump();
    await _show(tester, relay, relays: const ['wss://new.invalid']);
    await tester.pumpAndSettle();
    expect(find.text('#nostr · 1'), findsOneWidget);
    pending.complete(_result('oldtag'));
    await tester.pumpAndSettle();
    expect(find.text('#oldtag · 1'), findsNothing);
    expect(relay.calls.last, ['wss://new.invalid']);
  });

  testWidgets('timeout stops spinner, then a later original result is ignored',
      (tester) async {
    final pending = Completer<RelayQueryResult>();
    final relay = _Relay()..replies.add(() => pending.future);
    await _show(tester, relay);
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.textContaining('Trending lookup timed out.'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    pending.complete(_result('late'));
    await tester.pumpAndSettle();
    expect(find.text('#late · 1'), findsNothing);
  });

  testWidgets('duplicate deliveries and tag/text overlap count each note once',
      (tester) async {
    final event = _note('#nostr #nostr', tags: [
      ['t', 'Nostr'],
      ['t', 'nostr']
    ]);
    final relay = _Relay()
      ..replies.add(() async =>
          RelayQueryResult(events: [event, event], respondingRelays: 1));
    await _show(tester, relay);
    await tester.pumpAndSettle();
    expect(find.text('#nostr · 1'), findsOneWidget);
    expect(find.text('#nostr · 2'), findsNothing);
  });

  testWidgets('no configured relays makes no query and explains the next step',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay, relays: const []);
    await tester.pumpAndSettle();
    expect(relay.calls, isEmpty);
    expect(find.text('No relays are configured. Add one in Settings.'),
        findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
