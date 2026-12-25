import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/feed_curation.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _relayUrl = 'wss://example.invalid';
String _pk(int number) => number.toRadixString(16).padLeft(64, '0');
final _viewer = _pk(1);
final _friend = _pk(100);

// Display/service-boundary fixtures; these tests never use network ingress.
NostrEvent _event(int id, String author, String text, {int kind = 1}) =>
    NostrEvent(
      id: _pk(id),
      pubkey: author,
      createdAt: 1000 + id,
      kind: kind,
      tags: kind == 3
          ? [
              ['p', _friend]
            ]
          : const [],
      content: text,
      sig: ''.padLeft(128, '0'),
    );

FeedResult _feed(List<NostrEvent> notes) => FeedResult(
      notes: notes,
      profiles: const {},
      noteRelays: const {},
      connectedRelays: const [_relayUrl],
      failedRelays: const [],
    );

WebOfTrustSnapshot _snapshot({String? viewer}) => buildWebOfTrustSnapshot(
      viewer: viewer ?? _viewer,
      follows: {for (var i = 100; i <= 160; i++) _pk(i)},
      verifiedLists: const [],
    );

class _Identity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async => Identity(
        pubkey: _viewer,
        npub: Nip19.npubFromHex(_viewer),
      );
}

class _Relay extends RelayService {
  final batches = <({List<String> authors, Completer<FeedResult> result})>[];
  int graphQueries = 0;
  bool holdGraph = false;
  final pendingGraph = Completer<RelayQueryResult>();

  @override
  Future<FeedResult> fetchFeed(
    List<String> relays, {
    int limit = 20,
    List<String>? authors,
    void Function(String status)? onStatus,
  }) async {
    if (authors == null) {
      return _feed([
        _event(10, _friend, 'Trusted existing note'),
        _event(11, _pk(9999), 'Outside existing note'),
      ]);
    }
    final result = Completer<FeedResult>();
    batches.add((authors: List.of(authors), result: result));
    return result.future;
  }

  @override
  Future<Map<String, NoteEngagement>> fetchNoteEngagement(
    Iterable<String> noteIds,
    List<String> relays, {
    void Function(Map<String, NoteEngagement> counts)? onPartial,
  }) async =>
      const {};

  @override
  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async {
    graphQueries++;
    if (holdGraph) return pendingGraph.future;
    final authors = filter['authors'] as List?;
    return RelayQueryResult(
      events: authors?.contains(_viewer) == true
          ? [_event(20, _viewer, '', kind: 3)]
          : const [],
      respondingRelays: 1,
    );
  }
}

Future<void> _show(
  WidgetTester tester,
  _Relay relay, {
  WebOfTrustSnapshot? snapshot,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper),
    home: InteractionsScope(
      interactions: Interactions(
        identityService: _Identity(),
        relayService: relay,
        relays: const [_relayUrl],
        preferences: prefs,
        canSign: false,
        wotSnapshot: snapshot,
      ),
      child: Scaffold(
        body: HomeFeedPage(
          relays: const [_relayUrl],
          relayService: relay,
          onOpenRelaySettings: () {},
          loadImages: false,
          refreshToken: 1,
          viewerPubkey: _viewer,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

FilterChip _trustChip(WidgetTester tester) => tester.widget<FilterChip>(
      find
              .widgetWithText(FilterChip, 'Updating trust feed…')
              .evaluate()
              .isNotEmpty
          ? find.widgetWithText(FilterChip, 'Updating trust feed…')
          : find.widgetWithText(FilterChip, 'Web of Trust only'),
    );

void main() {
  testWidgets('same-account snapshot filters immediately without graph reload',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay, snapshot: _snapshot());
    expect(find.text('Outside existing note'), findsOneWidget);
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();

    expect(relay.graphQueries, 0);
    expect(find.text('Trusted existing note'), findsOneWidget);
    expect(find.text('Outside existing note'), findsNothing);
    expect(_trustChip(tester).selected, isTrue);
    expect(find.text('Updating trust feed…'), findsOneWidget);
  });

  testWidgets('both author batches start before either finishes',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay, snapshot: _snapshot());
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();
    expect(relay.batches, hasLength(2));
    expect(relay.batches[0].authors.length, 50);
    expect(relay.batches[1].authors.length, lessThanOrEqualTo(50));
    for (final batch in relay.batches) {
      expect(batch.result.isCompleted, isFalse);
      batch.result.complete(_feed([]));
    }
    await tester.pumpAndSettle();
    expect(_trustChip(tester).selected, isTrue);
    expect(find.text('Updating trust feed…'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one failed batch does not discard the other batch',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay, snapshot: _snapshot());
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();
    expect(relay.batches, hasLength(2));
    relay.batches[0].result.completeError(StateError('fixture batch failure'));
    relay.batches[1].result.complete(_feed([
      _event(30, _pk(160), 'Successful second batch'),
    ]));
    await tester.pumpAndSettle();
    expect(find.text('Successful second batch'), findsOneWidget);
    expect(_trustChip(tester).selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelled author requests cannot restore filter or stale notes',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay, snapshot: _snapshot());
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();
    await tester.tap(find.text('Updating trust feed…'));
    await tester.pump();
    expect(_trustChip(tester).selected, isFalse);
    expect(find.text('Outside existing note'), findsOneWidget);
    for (final batch in relay.batches) {
      batch.result.complete(_feed([
        _event(31, _friend, 'Discard cancelled response'),
      ]));
    }
    await tester.pumpAndSettle();
    expect(_trustChip(tester).selected, isFalse);
    expect(find.text('Discard cancelled response'), findsNothing);
    expect(find.text('Outside existing note'), findsOneWidget);
  });

  testWidgets('older toggle cannot clear a newer toggle loading state',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay, snapshot: _snapshot());
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();
    await tester.tap(find.text('Updating trust feed…'));
    await tester.pump();
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();
    expect(relay.batches, hasLength(4));
    for (final batch in relay.batches.take(2)) {
      batch.result.complete(_feed([]));
    }
    await tester.pump();
    await tester.pump();
    expect(find.text('Updating trust feed…'), findsOneWidget);
    for (final batch in relay.batches.skip(2)) {
      batch.result.complete(_feed([]));
    }
    await tester.pumpAndSettle();
    expect(find.text('Updating trust feed…'), findsNothing);
    expect(_trustChip(tester).selected, isTrue);
  });

  testWidgets(
      'another account snapshot is rejected and graph wait is cancellable',
      (tester) async {
    final relay = _Relay()..holdGraph = true;
    await _show(tester, relay, snapshot: _snapshot(viewer: _pk(2)));
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();
    expect(relay.graphQueries, 1);
    expect(relay.batches, isEmpty);
    expect(find.text('Loading trust list…'), findsOneWidget);
    await tester.tap(find.text('Loading trust list…'));
    await tester.pump();
    expect(_trustChip(tester).selected, isFalse);
    expect(find.text('Outside existing note'), findsOneWidget);
  });

  testWidgets('missing snapshot still loads a graph before querying authors',
      (tester) async {
    final relay = _Relay();
    await _show(tester, relay);
    await tester.tap(find.text('Web of Trust only'));
    await tester.pump();
    await tester.pump();
    expect(relay.graphQueries, greaterThan(0));
    expect(relay.batches, hasLength(1));
    relay.batches.single.result.complete(_feed([]));
    await tester.pumpAndSettle();
    expect(_trustChip(tester).selected, isTrue);
    expect(find.text('Outside existing note'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
