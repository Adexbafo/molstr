import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/profile/profile_page.dart';

const _relays = ['wss://notes.example', 'wss://profile.example'];

NostrEvent _metadata(String key, String name, {String? about}) =>
    NostrEvent.sign(
      privateKeyHex: key * 64,
      kind: 0,
      createdAt: 1700000000,
      content: jsonEncode({'name': name, if (about != null) 'about': about}),
    );

Identity _identity(NostrEvent event, IdentityType type) => Identity(
    pubkey: event.pubkey, npub: Nip19.npubFromHex(event.pubkey), type: type);

FeedResult _feed({ProfileMetadata? profile}) => FeedResult(
      notes: const [],
      profiles: {if (profile != null) profile.pubkey: profile},
      noteRelays: const {},
      connectedRelays: const ['wss://notes.example'],
      failedRelays: const [],
    );

class _Relay extends RelayService {
  final feeds = <Completer<FeedResult>>[];
  final feedAuthors = <List<String>>[];
  final lookups = <Completer<RelayQueryResult>>[];
  final lookupRelays = <List<String>>[];
  final lookupAuthors = <List<String>>[];

  @override
  Future<FeedResult> fetchFeed(List<String> relays,
      {int limit = 20,
      void Function(String)? onStatus,
      List<String>? authors}) {
    feedAuthors.add(List.of(authors ?? []));
    final result = Completer<FeedResult>();
    feeds.add(result);
    return result.future;
  }

  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays,
      {Duration timeout = const Duration(seconds: 6)}) async {
    if ((filter['kinds'] as List).contains(0)) {
      lookupRelays.add(List.of(relays));
      lookupAuthors.add(List<String>.from(filter['authors'] as List));
      final result = Completer<RelayQueryResult>();
      lookups.add(result);
      return result.future;
    }
    return const RelayQueryResult(events: [], respondingRelays: 1);
  }
}

// Profile display must not read/sign/decrypt through the signer.
class _NoSigner extends IdentityService {
  @override
  Future<Identity?> currentIdentity() =>
      throw StateError('Unexpected signer access during profile display');
}

Widget _page(Identity identity, _Relay relay,
        {List<String> relays = _relays, int token = 0}) =>
    MaterialApp(
      home: Scaffold(
        body: ProfilePage(
          identity: identity,
          identityService: _NoSigner(),
          relayService: relay,
          relays: relays,
          loadImages: false,
          onRemoveIdentity: () {},
          onAccountsChanged: () {},
          refreshToken: token,
        ),
      ),
    );

void main() {
  final local = _metadata('1', 'Local fixture');
  final amber = _metadata('2', 'Amber fixture');

  testWidgets('missing self metadata gets one configured-relay display lookup',
      (tester) async {
    final relay = _Relay();
    await tester.pumpWidget(_page(_identity(amber, IdentityType.amber), relay));
    relay.feeds.single.complete(_feed());
    await tester.pumpAndSettle();
    expect(relay.lookups, hasLength(1));
    expect(relay.lookupRelays.single, _relays);
    expect(relay.lookupAuthors.single, [amber.pubkey]);
    relay.lookups.single
        .complete(RelayQueryResult(events: [amber], respondingRelays: 1));
    await tester.pumpAndSettle();
    expect(find.text('Amber fixture'), findsOneWidget);
    expect(find.text('Amber'), findsOneWidget);
    // No refresh, signing prompt, timer or repeated feed query was required.
    await tester.pump(const Duration(seconds: 30));
    expect(relay.feeds, hasLength(1));
    expect(relay.lookups, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('complete feed metadata does not add a display lookup',
      (tester) async {
    final relay = _Relay();
    await tester
        .pumpWidget(_page(_identity(local, IdentityType.localKey), relay));
    relay.feeds.single
        .complete(_feed(profile: ProfileMetadata.fromKind0(local)));
    await tester.pumpAndSettle();
    expect(find.text('Local fixture'), findsOneWidget);
    expect(relay.lookups, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'empty display lookup is bounded and manual refresh stays available',
      (tester) async {
    final relay = _Relay();
    await tester.pumpWidget(_page(_identity(amber, IdentityType.amber), relay));
    relay.feeds.single.complete(_feed());
    await tester.pumpAndSettle();
    expect(relay.lookups, hasLength(1));
    relay.lookups.single
        .complete(const RelayQueryResult(events: [], respondingRelays: 0));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    expect(relay.feeds, hasLength(1));
    expect(relay.lookups, hasLength(1));
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    expect(relay.feeds, hasLength(2));
    relay.feeds.last.complete(_feed(profile: ProfileMetadata.fromKind0(amber)));
    await tester.pumpAndSettle();
    expect(find.text('Amber fixture'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('account replacement starts its own load and rejects old feed',
      (tester) async {
    final relay = _Relay();
    await tester
        .pumpWidget(_page(_identity(local, IdentityType.localKey), relay));
    await tester.pumpWidget(_page(_identity(amber, IdentityType.amber), relay));
    expect(relay.feeds, hasLength(2));
    expect(relay.feedAuthors.last, [amber.pubkey]);
    relay.feeds.last.complete(_feed(profile: ProfileMetadata.fromKind0(amber)));
    await tester.pumpAndSettle();
    relay.feeds.first
        .complete(_feed(profile: ProfileMetadata.fromKind0(local)));
    await tester.pumpAndSettle();
    expect(find.text('Amber fixture'), findsOneWidget);
    expect(find.text('Local fixture'), findsNothing);
    expect(find.text('Amber'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late metadata from a previous account cannot replace the header',
      (tester) async {
    final relay = _Relay();
    await tester
        .pumpWidget(_page(_identity(local, IdentityType.localKey), relay));
    relay.feeds.single.complete(_feed());
    await tester.pumpAndSettle();
    expect(relay.lookups, hasLength(1));
    await tester.pumpWidget(_page(_identity(amber, IdentityType.amber), relay));
    relay.feeds.last.complete(_feed(profile: ProfileMetadata.fromKind0(amber)));
    await tester.pumpAndSettle();
    relay.lookups.single
        .complete(RelayQueryResult(events: [local], respondingRelays: 1));
    await tester.pumpAndSettle();
    expect(find.text('Amber fixture'), findsOneWidget);
    expect(find.text('Local fixture'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('service replacement ignores an old in-flight feed',
      (tester) async {
    final old = _Relay();
    final next = _Relay();
    final identity = _identity(amber, IdentityType.amber);
    await tester.pumpWidget(_page(identity, old));
    await tester.pumpWidget(_page(identity, next));
    expect(next.feeds, hasLength(1));
    next.feeds.single
        .complete(_feed(profile: ProfileMetadata.fromKind0(amber)));
    await tester.pumpAndSettle();
    old.feeds.single.completeError(StateError('Old service failed late'));
    await tester.pumpAndSettle();
    expect(find.text('Amber fixture'), findsOneWidget);
    expect(find.text('Could not load your profile from your relays.'),
        findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('in-place configured-relay edits start a new scoped load',
      (tester) async {
    final relay = _Relay();
    final relays = ['wss://old.example'];
    final identity = _identity(amber, IdentityType.amber);
    await tester.pumpWidget(_page(identity, relay, relays: relays));
    relays[0] = 'wss://new.example';
    await tester.pumpWidget(_page(identity, relay, relays: relays));
    expect(relay.feeds, hasLength(2));
    relay.feeds.last.complete(_feed());
    await tester.pumpAndSettle();
    expect(relay.lookupRelays.single, ['wss://new.example']);
    relay.lookups.single
        .complete(RelayQueryResult(events: [amber], respondingRelays: 1));
    relay.feeds.first.complete(_feed());
    await tester.pumpAndSettle();
    expect(find.text('Amber fixture'), findsOneWidget);
    expect(relay.lookups, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  for (final type in [
    IdentityType.localKey,
    IdentityType.amber,
    IdentityType.bunker
  ]) {
    for (final width in [390.0, 1100.0]) {
      testWidgets('$type tag scrolls with its profile banner at width $width',
          (tester) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final event = _metadata('3', 'Scrolling fixture',
            about: List.filled(80, 'A long profile line.').join('\n'));
        final relay = _Relay();
        await tester.pumpWidget(_page(_identity(event, type), relay));
        relay.feeds.single
            .complete(_feed(profile: ProfileMetadata.fromKind0(event)));
        await tester.pumpAndSettle();
        final tag = find.byKey(const ValueKey('profile-identity-type'));
        expect(tag, findsOneWidget);
        expect(find.ancestor(of: tag, matching: find.byType(NestedScrollView)),
            findsOneWidget);
        final top = tester.getTopLeft(tag).dy;
        expect(top, greaterThanOrEqualTo(0));
        await tester.drag(find.byType(NestedScrollView), const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(tester.getBottomRight(tag).dy, lessThan(0));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
