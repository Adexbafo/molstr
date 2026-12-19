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

class _Route extends TorProxyService {
  _Route(SharedPreferences prefs) : super(preferences: prefs);
  int connects = 0;
  @override
  bool get isInstalled => true;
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
    expect(route.connects, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    target.dispose();
  });
}
