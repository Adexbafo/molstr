import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/settings/settings_page.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Identity extends IdentityService {
  _Identity(this.account);
  final Identity account;
  @override
  Future<Identity?> currentIdentity() async => account;
}

class _Relay extends RelayService {
  _Relay(this.event);
  final NostrEvent event;
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays,
          {Duration timeout = const Duration(seconds: 6)}) async =>
      RelayQueryResult(events: [event], respondingRelays: 1);
}

void main() {
  testWidgets('relay additions require confirmation and keep custom relays',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final pubkey = 'a' * 64;
    final identity =
        _Identity(Identity(pubkey: pubkey, npub: Nip19.npubFromHex(pubkey)));
    final relay = _Relay(NostrEvent(
        id: '1' * 64,
        pubkey: pubkey,
        createdAt: 1,
        kind: 10002,
        content: '',
        sig: '0' * 128,
        tags: [
          ['r', 'wss://read.example', 'read'],
          ['r', 'wss://write.example', 'write']
        ]));
    var relays = <String>['wss://custom.example'];
    var merges = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StatefulBuilder(
      builder: (context, update) => SettingsPage(
        preset: MolStrPreset.paper,
        font: MolStrFont.atkinson,
        onPresetChanged: (_) async {},
        onFontChanged: (_) async {},
        relays: relays,
        onAddRelay: (_) async {},
        onRemoveRelay: (_) async {},
        onResetRelays: () async {},
        onMergeRelays: (additions) async {
          merges++;
          update(() => relays = [...relays, ...additions]);
          return additions.length;
        },
        loadImages: false,
        onLoadImagesChanged: (_) async {},
        onOpenTools: () {},
        onOpenDmRelays: () {},
        identityService: identity,
        relayService: relay,
        torProxyService: TorProxyService(preferences: prefs),
        preferences: prefs,
        selectedRelays: relays,
      ),
    ))));
    await tester.scrollUntilVisible(find.text('Update starter relays'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Update starter relays'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update starter relays'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Existing relays will be kept'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(merges, 0);
    await tester.ensureVisible(find.text('Update starter relays'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update starter relays'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add relays'));
    await tester.pumpAndSettle();
    expect(relays,
        containsAll(['wss://custom.example', ...RelayService.defaultRelays]));
    expect(merges, 1);
    await tester.ensureVisible(find.text('Import account relays'));
    await tester.tap(find.text('Import account relays'));
    await tester.pumpAndSettle();
    expect(find.textContaining('wss://read.example'), findsOneWidget);
    expect(find.textContaining('wss://write.example'), findsOneWidget);
    await tester.tap(find.text('Add relays'));
    await tester.pumpAndSettle();
    expect(
        relays,
        containsAll([
          'wss://custom.example',
          'wss://read.example',
          'wss://write.example'
        ]));
    expect(merges, 2);
  });
}
