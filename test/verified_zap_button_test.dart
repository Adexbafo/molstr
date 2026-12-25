import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/ui/payments/verified_zap_button.dart';

import 'package:molstr/core/payments/zap_receipt_session.dart';
import 'package:molstr/core/payments/zap_relay_adapter.dart';
import 'package:molstr/core/payments/zap_relay_collection.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/ui/payments/zap_request_avatars.dart';
import 'package:molstr/ui/widgets/molstr_avatar.dart';

class _Adapter extends ZapRelayAdapter {
  _Adapter(super.routing, this.snapshot);
  Future<ZapRelaySnapshot?> snapshot;
  int calls = 0;
  @override
  void cancel() {}
  @override
  Future<ZapRelaySnapshot?> collect({
    required Set<Uri> configuredRelays,
    required Set<String> authors,
    required Set<String> targetIds,
    Iterable<NostrEvent> previousProfiles = const [],
    Set<String> previouslyBlocked = const {},
    Duration timeout = const Duration(seconds: 5),
  }) {
    calls++;
    return snapshot;
  }
}

class _Operation implements ZapProviderLookupOperation {
  _Operation(String key)
      : result = Future.value(ZapProviderLookupResponse(
            statusCode: 200,
            body: jsonEncode({'allowsNostr': true, 'nostrPubkey': key})));
  @override
  final Future<ZapProviderLookupResponse> result;
  @override
  void cancel() {}
}

class _Lookup implements ZapProviderLookup {
  int calls = 0;
  @override
  ZapProviderLookupOperation start(Uri url) {
    calls++;
    return _Operation(NostrEvent.sign(
            privateKeyHex: '33' * 32,
            kind: 0,
            content: '',
            createdAt: 1700000000)
        .pubkey);
  }
}

Future<ZapRelaySnapshot?> _snapshot(NostrEvent target, TorProxyService route) {
  final collection = ZapRelayCollection(
      relayIds: {'wss://relay.example'},
      authors: {target.pubkey},
      targetIds: {target.id},
      routingGeneration: () => route.routingGeneration);
  collection.add(
      'wss://relay.example',
      NostrEvent.sign(
          privateKeyHex: '11' * 32,
          kind: 0,
          content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
          createdAt: 1700000000));
  final receipt = NostrEvent.sign(
      privateKeyHex: '33' * 32,
      kind: 9735,
      content: '',
      createdAt: 1700000100,
      tags: [
        ['p', target.pubkey],
        ['e', target.id],
        [
          'description',
          File('test/fixtures/zap_validation/request.json').readAsStringSync()
        ],
        [
          'bolt11',
          File('test/fixtures/zap_validation/invoice.txt')
              .readAsStringSync()
              .trim()
        ],
        ['preimage', '55' * 32],
      ]);
  collection.add('wss://relay.example', receipt);
  collection.add('wss://relay.example', receipt);
  collection.endOfStoredEvents('wss://relay.example');
  return collection.finish();
}

class _Route extends TorProxyService {
  _Route(SharedPreferences prefs) : super(preferences: prefs);
  int connects = 0;
  bool installed = true;
  @override
  bool get isInstalled => installed;
  @override
  RoutedWebSocket connectCancellableWebSocket(Uri uri,
      {SecurityContext? securityContext}) {
    connects++;
    throw const SocketException('test: no network');
  }
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    testWidgets('Verify zaps is an accessible icon-only control on $platform',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final route = _Route(prefs);
      final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'Icon-only verification control',
        createdAt: 1700000000,
      );
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(platform: platform),
          home: InteractionsScope(
            interactions: Interactions(
              identityService: IdentityService(),
              relayService: RelayService(),
              relays: const ['wss://relay.example'],
              preferences: prefs,
              canSign: false,
              torProxyService: route,
            ),
            child: Scaffold(body: VerifiedZapButton(target: target)),
          ),
        ));
        expect(find.byType(IconButton), findsOneWidget);
        expect(find.byIcon(Icons.verified_outlined), findsOneWidget);
        expect(find.byTooltip('Verify zaps'), findsOneWidget);
        expect(find.bySemanticsLabel('Verify zaps'), findsOneWidget);
        expect(find.text('Verify zaps'), findsNothing);
        expect(route.connects, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets(
      'opening a badge shows privacy notice; only explicit Check starts networking',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final route = _Route(prefs);
    final target = NostrEvent.fromJsonVerified(jsonDecode(
      File('test/fixtures/zap_validation/target.json').readAsStringSync(),
    ) as Map<String, dynamic>)!;
    await tester.pumpWidget(MaterialApp(
        home: InteractionsScope(
      interactions: Interactions(
          identityService: IdentityService(),
          relayService: RelayService(),
          relays: const ['wss://relay.example'],
          preferences: prefs,
          canSign: false,
          torProxyService: route),
      child: Scaffold(body: VerifiedZapButton(target: target)),
    )));
    expect(route.connects, 0);
    await tester.tap(find.byTooltip('Verify zaps'));
    await tester.pumpAndSettle();
    expect(find.textContaining('provider sees'), findsOneWidget);
    expect(find.textContaining('not the human recipient'), findsOneWidget);
    expect(route.connects, 0);
    await tester.ensureVisible(find.text('Check receipts now'));
    await tester.tap(find.text('Check receipts now'));
    await tester.pumpAndSettle();
    expect(route.connects, 1);
    expect(find.textContaining('No subtotal is shown'), findsOneWidget);
    await tester.ensureVisible(find.text('Close'));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'replacing a note while its receipt modal is open dismisses only that stale modal',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final route = _Route(prefs);
    final target = ValueNotifier(NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'first',
        createdAt: 1700000000));
    await tester.pumpWidget(MaterialApp(
        home: InteractionsScope(
      interactions: Interactions(
          identityService: IdentityService(),
          relayService: RelayService(),
          relays: const ['wss://relay.example'],
          preferences: prefs,
          canSign: false,
          torProxyService: route),
      child: Scaffold(
          body: ValueListenableBuilder<NostrEvent>(
              valueListenable: target,
              builder: (_, note, __) => VerifiedZapButton(target: note))),
    )));
    await tester.tap(find.byTooltip('Verify zaps'));
    await tester.pumpAndSettle();
    expect(find.text('Verify observed zaps'), findsOneWidget);
    target.value = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'replacement',
        createdAt: 1700000001);
    await tester.pumpAndSettle();
    expect(find.text('Verify observed zaps'), findsNothing);
    expect(find.byTooltip('Verify zaps'), findsOneWidget);
    await tester.tap(find.byTooltip('Verify zaps'));
    await tester.pumpAndSettle();
    expect(find.text('Verify observed zaps'), findsOneWidget);
    expect(route.connects, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    target.dispose();
  });
  for (final change in ['relays', 'account', 'inactive']) {
    testWidgets(
        'receipt modal retires on $change context change without lookup',
        (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() => tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final route = _Route(prefs);
      final identity = IdentityService();
      final relayService = RelayService();
      final revision = ValueNotifier(0);
      addTearDown(revision.dispose);
      final target = NostrEvent.sign(
          privateKeyHex: '1' * 64,
          kind: 1,
          content: 'scope test',
          createdAt: 1700000000);
      await tester.pumpWidget(MaterialApp(
          home: ValueListenableBuilder<int>(
              valueListenable: revision,
              builder: (_, value, child) => InteractionsScope(
                  interactions: Interactions(
                      identityService: identity,
                      relayService: relayService,
                      relays: [
                        value == 1 && change == 'relays'
                            ? 'wss://replacement.example'
                            : 'wss://relay.example'
                      ],
                      preferences: prefs,
                      canSign: false,
                      torProxyService: route,
                      moderationViewer: (
                        pubkey:
                            value == 1 && change == 'account' ? 'a' * 64 : null,
                        loading: false,
                        generation: identity.mutationGeneration
                      )),
                  child: Scaffold(body: VerifiedZapButton(target: target))))));
      await tester.tap(find.byTooltip('Verify zaps'));
      await tester.pumpAndSettle();
      if (change == 'inactive') {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      } else {
        revision.value++;
      }
      await tester.pumpAndSettle();
      expect(find.text('Verify observed zaps'), findsNothing);
      expect(route.connects, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('closed receipt modal cannot reuse its queued Check callback',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final route = _Route(prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'stale Check',
        createdAt: 1700000000);
    await tester.pumpWidget(MaterialApp(
        home: InteractionsScope(
            interactions: Interactions(
                identityService: IdentityService(),
                relayService: RelayService(),
                relays: ['wss://relay.example'],
                preferences: prefs,
                canSign: false,
                torProxyService: route),
            child: Scaffold(body: VerifiedZapButton(target: target)))));
    final open = tester.widget<IconButton>(find.byType(IconButton)).onPressed!;
    open();
    open();
    await tester.pumpAndSettle();
    expect(find.text('Verify observed zaps'), findsOneWidget);
    final staleCheck = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Check receipts now'))
        .onPressed!;
    await tester.ensureVisible(find.text('Close'));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    staleCheck();
    await tester.pumpAndSettle();
    expect(route.connects, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final invalidation in ['inactive', 'route installation']) {
    testWidgets(
        'explicit authenticated snapshot displays request keys until $invalidation loss',
        (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final route = _Route(prefs);
        final target = NostrEvent.fromJsonVerified(jsonDecode(
            File('test/fixtures/zap_validation/target.json')
                .readAsStringSync()) as Map<String, dynamic>)!;
        final lookup = _Lookup();
        final adapter = _Adapter(route, _snapshot(target, route));
        late ZapReceiptSession session;
        await tester.pumpWidget(MaterialApp(
            home: InteractionsScope(
                interactions: Interactions(
                    identityService: IdentityService(),
                    relayService: RelayService(),
                    relays: ['wss://relay.example'],
                    preferences: prefs,
                    canSign: false,
                    torProxyService: route),
                child: Scaffold(
                    body: VerifiedZapButton(
                        target: target,
                        sessionFactory: (target, routing, current) => session =
                            ZapReceiptSession(
                                target: target,
                                routing: routing,
                                isContextCurrent: current,
                                adapterOverride: adapter,
                                lookupOverride: lookup))))));
        expect(find.byType(ZapRequestAvatars), findsNothing);
        expect(adapter.calls, 0);
        await tester.tap(find.byTooltip('Verify zaps'));
        await tester.pumpAndSettle();
        expect(lookup.calls, 0);
        await tester.ensureVisible(find.text('Check receipts now'));
        await tester.tap(find.text('Check receipts now'));
        // Invoice inspection uses a real worker isolate; wait without advancing TTL.
        for (var i = 0; i < 100 && session.busy; i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
        expect(session.busy, isFalse);
        expect(session.aggregate?.ignoredDuplicates, 1);
        expect(lookup.calls, 1);
        await tester.ensureVisible(find.text('Close'));
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(find.text('21 sats observed'), findsOneWidget);
        expect(
            find.bySemanticsLabel(
                RegExp(r'1 public request key\(s\); not verified people')),
            findsOneWidget);
        expect(find.byType(MolStrAvatar), findsOneWidget);
        final avatar = tester.widget<MolStrAvatar>(find.byType(MolStrAvatar));
        expect(avatar.picture, isNull);
        expect(avatar.loadImages, isFalse);
        expect(route.connects, 0);
        if (invalidation == 'inactive') {
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
        } else {
          route.installed = false;
          expect(session.aggregate, isNull);
          route.installed = true;
          // A passive getter cannot call setState during build. Its existing
          // expiry tick must still retire the visible subtotal/avatar stack.
          await tester.pump(const Duration(seconds: 2));
          await tester.pumpAndSettle();
          expect(adapter.calls, 1);
          expect(lookup.calls, 1);
        }
        expect(find.text('21 sats observed'), findsNothing);
        expect(find.byType(MolStrAvatar), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('key stack is deterministic, unique, bounded and RTL-aware',
      (tester) async {
    Widget frame(List<String> senders) => MaterialApp(
        home: Scaffold(
            body: Directionality(
                textDirection: TextDirection.rtl,
                child: ZapRequestAvatars(senders: senders))));
    await tester.pumpWidget(frame(['ff', 'aa', 'cc', 'bb', 'ee', 'dd', 'aa']));
    expect(find.byType(MolStrAvatar), findsNWidgets(4));
    expect(
        tester
            .widgetList<MolStrAvatar>(find.byType(MolStrAvatar))
            .map((e) => e.name),
        ['aa', 'bb', 'cc', 'dd']);
    expect(find.text('+2'), findsOneWidget);
    final positions = tester
        .widgetList<PositionedDirectional>(find.byType(PositionedDirectional))
        .toList();
    expect(positions.map((p) => p.start), [0, 17, 34, 51]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(frame([]));
    expect(find.byType(MolStrAvatar), findsNothing);
    expect(find.byType(Tooltip), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
