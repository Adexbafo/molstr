// Real shell -> Settings -> Backup -> Restore callback-chain integration.
// Completion is injected after a reviewed synthetic-memory import, not after a
// real native picker/decryption. Real callback emission and failure safeguards
// are covered separately by hybrid_restore_page_test.dart.
// No real platform keyring, user backup, relay socket, signer or payment.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/settings/hybrid_backup_page.dart';
import 'package:molstr/features/settings/hybrid_restore_page.dart';
import 'package:molstr/features/settings/settings_page.dart';
import 'package:molstr/main.dart';
import 'package:molstr/ui/shell/adaptive_shell.dart';
import 'package:molstr/ui/theme/app_theme.dart';

import 'local_identity_restore_test.dart' show RestoreMemoryStorage;

class _Identity extends IdentityService {
  _Identity(RestoreMemoryStorage storage) : super(storage: storage);
  bool failCurrentRead = false;
  @override
  Future<Identity?> currentIdentity() {
    if (failCurrentRead) throw StateError('Synthetic identity reload failure');
    return super.currentIdentity();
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

Future<Identity> _restoreSynthetic(IdentityService service) async {
  final credential = Nip19.nsecFromHex('11' * 32);
  final review = await service.reviewLocalIdentityRestore(credential,
      isContextCurrent: () => true);
  return service.restoreLocalIdentityReviewed(credential,
      review: review, isContextCurrent: () => true);
}

AdaptiveShell _shell(WidgetTester tester) =>
    tester.widget<AdaptiveShell>(
        find.byType(AdaptiveShell, skipOffstage: false));

Future<void> _mount(
    WidgetTester tester, IdentityService service, _Relays relays) async {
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
      identityServiceOverride: service,
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _scrollToText(
    WidgetTester tester, Finder page, String label) async {
  expect(page, findsOneWidget);
  // ListView creates elements lazily: ensureVisible alone cannot discover a
  // tile below the built viewport. Scroll only the active page, never another
  // tab's retained scrollable in the shell's IndexedStack.
  final scrollable = find.descendant(
    of: page,
    matching: find.byType(Scrollable),
  ).first;
  expect(scrollable, findsOneWidget);
  final target = find.descendant(of: page, matching: find.text(label));
  await tester.scrollUntilVisible(
    target,
    350,
    scrollable: scrollable,
    maxScrolls: 30,
  );
  expect(target, findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<HybridRestorePage> _openRestore(WidgetTester tester) async {
  _shell(tester).onDestinationSelected(MolStrTab.settings.index);
  await tester.pumpAndSettle();
  await _scrollToText(
      tester, find.byType(SettingsPage), 'Hybrid encrypted backup');
  await _scrollToText(tester, find.byType(HybridBackupPage),
      'Restore encrypted local identity');
  return tester.widget<HybridRestorePage>(find.byType(HybridRestorePage));
}

Future<void> _backToProfile(WidgetTester tester) async {
  // Use normal Back results, not Done, to prove the notification already fired.
  Navigator.of(tester.element(find.byType(HybridRestorePage))).pop();
  await tester.pumpAndSettle();
  Navigator.of(tester.element(find.byType(HybridBackupPage))).pop();
  await tester.pumpAndSettle();
  _shell(tester).onDestinationSelected(MolStrTab.profile.index);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secure, (call) async {
      if (call.method == 'read') return null;
      throw StateError('No platform credential writes/deletes in this fixture');
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secure, null);
  });

  testWidgets('completion reloads signed-out shell before Done without Switch',
      (tester) async {
    final storage = RestoreMemoryStorage();
    final service = _Identity(storage);
    final relays = _Relays();
    await _mount(tester, service, relays);
    expect(_shell(tester).identity, isNull);
    final child = await _openRestore(tester);
    expect(child.onIdentityRestored, isNotNull);
    final restored = await _restoreSynthetic(service);
    expect(_shell(tester).identity, isNull);
    await child.onIdentityRestored!();
    await tester.pumpAndSettle();
    expect(_shell(tester).identity?.npub, restored.npub);
    expect(find.byType(HybridRestorePage), findsOneWidget);
    await _backToProfile(tester);
    expect(find.text('No Nostr identity connected'), findsNothing);
    expect(_shell(tester).identity?.npub, restored.npub);
    expect(storage.writes.length, 4); // No second active-selection write.
    expect(storage.deletes, isEmpty);
    expect(relays.homeLoads, 0); // Home still requires explicit connect.
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('opening and cancelling restore never changes signed-out shell',
      (tester) async {
    final storage = RestoreMemoryStorage();
    final relays = _Relays();
    await _mount(tester, _Identity(storage), relays);
    await _openRestore(tester);
    await _backToProfile(tester);
    expect(find.text('No Nostr identity connected'), findsOneWidget);
    expect(_shell(tester).identity, isNull);
    expect(storage.writes, isEmpty);
    expect(storage.deletes, isEmpty);
    expect(relays.homeLoads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shell reload error does not erase or repeat completed import',
      (tester) async {
    final storage = RestoreMemoryStorage();
    final service = _Identity(storage);
    final relays = _Relays();
    await _mount(tester, service, relays);
    final child = await _openRestore(tester);
    final restored = await _restoreSynthetic(service);
    service.failCurrentRead = true;
    await child.onIdentityRestored!();
    await tester.pumpAndSettle();
    await _backToProfile(tester);
    expect(find.text('Could not read identity from secure storage.'),
        findsOneWidget);
    expect(storage.data['molstr.active.pubkey'], restored.pubkey);
    expect(storage.writes.length, 4);
    expect(storage.deletes, isEmpty);
    expect(relays.homeLoads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('fresh shell loads restored selection without another import',
      (tester) async {
    final storage = RestoreMemoryStorage();
    final restored = await _restoreSynthetic(_Identity(storage));
    final relays = _Relays();
    await _mount(tester, _Identity(storage), relays);
    expect(_shell(tester).identity?.npub, restored.npub);
    expect(storage.writes.length, 4);
    expect(storage.deletes, isEmpty);
    expect(relays.homeLoads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('navigation helper builds an offscreen lazy-list target',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView.builder(
          itemCount: 80,
          itemBuilder: (_, index) => SizedBox(
            height: 100,
            child: Text(index == 60 ? 'Lazy target' : 'Row $index'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Lazy target'), findsNothing);
    await _scrollToText(tester, find.byType(Scaffold), 'Lazy target');
    expect(find.text('Lazy target'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shell lookup retains access behind a pushed route',
      (tester) async {
    await _mount(tester, _Identity(RestoreMemoryStorage()), _Relays());
    Navigator.of(tester.element(find.byType(AdaptiveShell))).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Cover route')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AdaptiveShell), findsNothing);
    expect(_shell(tester).identity, isNull);
    Navigator.of(tester.element(find.text('Cover route'))).pop();
    await tester.pumpAndSettle();
    expect(_shell(tester).identity, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
