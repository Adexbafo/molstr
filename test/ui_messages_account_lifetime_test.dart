import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/features/messages/messages_page.dart';
import 'package:molstr/features/profile/profile_page.dart';
import 'package:molstr/main.dart';
import 'package:molstr/ui/theme/app_theme.dart';

// Shell integration, not a hand-keyed imitation of the Messages page.
// Empty selected relays, fake relay reads and read-only fake secure storage:
// no real network, signer prompt, credential write, journal or payment.
class _Identity extends IdentityService {
  _Identity(this.account);
  Identity? account;
  Completer<Identity?>? nextRead;
  int decryptions = 0;

  @override
  Future<Identity?> currentIdentity() {
    final held = nextRead;
    nextRead = null;
    return held?.future ?? Future.value(account);
  }

  @override
  Future<String?> currentNsecHex() async => null;

  @override
  Future<String?> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
  }) async {
    decryptions++;
    throw StateError('Unexpected signer call from account-lifetime fixture');
  }
}

class _Relays extends RelayService {
  int homeLoads = 0;

  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      const RelayQueryResult(events: [], respondingRelays: 0);

  @override
  Future<RelayQueryResult> queryEventsMulti(
          List<Map<String, dynamic>> filters, List<String> relays) async =>
      const RelayQueryResult(events: [], respondingRelays: 0);

  @override
  Future<FeedResult> fetchFeed(List<String> relays,
      {int limit = 20,
      List<String>? authors,
      void Function(String status)? onStatus}) async {
    if (authors == null) homeLoads++;
    return const FeedResult(
        notes: [],
        profiles: {},
        noteRelays: {},
        connectedRelays: [],
        failedRelays: []);
  }
}

Identity _account(String hex, IdentityType type) =>
    Identity(pubkey: hex, npub: Nip19.npubFromHex(hex), type: type);

Finder get _messages => find.byType(MessagesPage, skipOffstage: false);
Finder get _profile => find.byType(ProfilePage, skipOffstage: false);
Finder get _home => find.byType(HomeFeedPage, skipOffstage: false);

Future<void> _show(
    WidgetTester tester, _Identity identity, _Relays relays) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
    home: MolStrShell(
      preset: MolStrPreset.paper,
      font: MolStrFont.inter,
      fontScale: MolStrFontScale.standard,
      loadImages: false,
      onPresetChanged: (_) async {},
      onFontChanged: (_) async {},
      onFontScaleChanged: (_) async {},
      onLoadImagesChanged: (_) async {},
      relays: const [],
      relayService: relays,
      onAddRelay: (_) async {},
      onRemoveRelay: (_) async {},
      onResetRelays: () async {},
      onMergeRelays: (_) async => 0,
      preferences: prefs,
      torProxyService: TorProxyService(preferences: prefs),
      identityServiceOverride: identity,
    ),
  ));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secure, (call) async {
      if (call.method == 'read') return null;
      throw StateError(
          'No secure-storage writes/deletes allowed in this fixture');
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secure, null);
  });

  testWidgets('initial identity completion activates a fresh Messages element',
      (tester) async {
    final account = _account('a' * 64, IdentityType.amber);
    final identity = _Identity(account);
    final held = Completer<Identity?>();
    identity.nextRead = held;
    final relays = _Relays();
    await _show(tester, identity, relays);
    final loadingState = tester.state(_messages);
    expect(tester.widget<MessagesPage>(_messages).pubkey, isNull);
    held.complete(account);
    await tester.pumpAndSettle();
    expect(loadingState.mounted, isFalse);
    expect(tester.widget<MessagesPage>(_messages).pubkey, account.pubkey);
    expect(identity.decryptions, 0);
    expect(relays.homeLoads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('A to B retires Messages during identity read but preserves Home',
      (tester) async {
    final a = _account('a' * 64, IdentityType.amber);
    final b = _account('b' * 64, IdentityType.bunker);
    final identity = _Identity(a);
    final relays = _Relays();
    await _show(tester, identity, relays);
    await tester.pumpAndSettle();
    final oldMessages = tester.state(_messages);
    final oldHome = tester.state(_home);
    final held = Completer<Identity?>();
    identity.account = b;
    identity.nextRead = held;
    tester.widget<ProfilePage>(_profile).onAccountsChanged();
    await tester.pump();
    final loadingMessages = tester.state(_messages);
    expect(oldMessages.mounted, isFalse);
    expect(tester.widget<MessagesPage>(_messages).pubkey, isNull);
    expect(tester.state(_home), same(oldHome));
    held.complete(b);
    await tester.pumpAndSettle();
    expect(loadingMessages.mounted, isFalse);
    expect(tester.widget<MessagesPage>(_messages).pubkey, b.pubkey);
    expect(tester.widget<MessagesPage>(_messages).identityType, b.type);
    expect(identity.decryptions, 0);
    expect(relays.homeLoads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'failed identity refresh does not retain the previous Messages state',
      (tester) async {
    final identity = _Identity(_account('a' * 64, IdentityType.amber));
    final relays = _Relays();
    await _show(tester, identity, relays);
    await tester.pumpAndSettle();
    final oldMessages = tester.state(_messages);
    final held = Completer<Identity?>();
    identity.nextRead = held;
    tester.widget<ProfilePage>(_profile).onAccountsChanged();
    await tester.pump();
    expect(oldMessages.mounted, isFalse);
    expect(tester.widget<MessagesPage>(_messages).pubkey, isNull);
    held.completeError(StateError('Fixture identity read failed'));
    await tester.pumpAndSettle();
    expect(tester.widget<MessagesPage>(_messages).pubkey, isNull);
    expect(identity.decryptions, 0);
    expect(relays.homeLoads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('same-account revalidation also retires old Messages callbacks',
      (tester) async {
    final identity = _Identity(_account('a' * 64, IdentityType.amber));
    final relays = _Relays();
    await _show(tester, identity, relays);
    await tester.pumpAndSettle();
    final oldMessages = tester.state(_messages);
    tester.widget<ProfilePage>(_profile).onAccountsChanged();
    await tester.pumpAndSettle();
    expect(oldMessages.mounted, isFalse);
    expect(tester.widget<MessagesPage>(_messages).pubkey,
        identity.account!.pubkey);
    expect(identity.decryptions, 0);
    expect(relays.homeLoads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
