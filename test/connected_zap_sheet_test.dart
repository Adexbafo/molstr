import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/ui/payments/connected_zap_sheet.dart';

class _Identity extends IdentityService {
  int reads = 0;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    return null;
  }
}

class _Relays extends RelayService {
  int queries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    queries++;
    throw const SocketException('no network allowed');
  }
}

void main() {
  testWidgets(
      'opening and consenting do not query relays, read keys, initialize or pay',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity();
    final relays = _Relays();
    final routing = TorProxyService(preferences: prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test note',
        createdAt: 1700000000);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectedZapSheet(
                target: target,
                relays: const ['wss://relay.example'],
                identityService: identity,
                relayService: relays,
                routing: routing))));
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    await tester.enterText(find.byType(TextField), '0');
    await tester.ensureVisible(find.text('Review connected-wallet zap'));
    await tester.tap(find.text('Review connected-wallet zap'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a positive whole-satoshi amount.'), findsOneWidget);
    expect(identity.reads, 0);
    expect(relays.queries, 0);
  });
}
