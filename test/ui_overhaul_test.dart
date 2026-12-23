import 'dart:convert';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:molstr/core/app_build_identity.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/note_engagement.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/composer/note_composer_page.dart';
import 'package:molstr/features/discover/discover_page.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/features/messages/messages_page.dart';
import 'package:molstr/features/messages/chat_page.dart';
import 'package:molstr/features/notifications/notifications_page.dart';
import 'package:molstr/features/profile/profile_page.dart';
import 'package:molstr/features/profile/user_profile_page.dart';
import 'package:molstr/features/settings/settings_page.dart';
import 'package:molstr/features/wallet/monero_wallet_section.dart';
import 'package:molstr/features/wallet/wallet_page.dart';
import 'package:molstr/ui/shell/adaptive_shell.dart';
import 'package:molstr/ui/theme/app_design_tokens.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr/ui/widgets/molstr_qr_box.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemorySecureStorage extends FlutterSecureStorage {
  _MemorySecureStorage([Map<String, String>? initial]) : _data = {...?initial};

  final Map<String, String> _data;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      _data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }
}

class _FixedIdentity extends IdentityService {
  _FixedIdentity(this.identity);
  final Identity identity;
  @override
  Future<Identity?> currentIdentity() async => identity;
}

class _FakeRelayService extends RelayService {
  _FakeRelayService({
    required super.preferences,
    this.events = const [],
    this.feedResult,
  });

  final List<NostrEvent> events;
  final FeedResult? feedResult;

  @override
  Future<RelayQueryResult> queryTrendingEvents(List<String> relays) =>
      queryEvents({
        'kinds': [1],
        'limit': 24
      }, relays);

  @override
  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    return RelayQueryResult(
      events: events,
      respondingRelays: 1,
    );
  }

  @override
  Future<FeedResult> fetchFeed(
    List<String> relays, {
    int limit = 20,
    void Function(String status)? onStatus,
    List<String>? authors,
  }) async {
    return feedResult ??
        const FeedResult(
          notes: [],
          profiles: {},
          noteRelays: {},
          connectedRelays: ['wss://relay.example'],
          failedRelays: [],
        );
  }

  @override
  Future<Map<String, NoteEngagement>> fetchNoteEngagement(
    Iterable<String> noteIds,
    List<String> relays, {
    void Function(Map<String, NoteEngagement> counts)? onPartial,
  }) async {
    return const {};
  }
}

Future<void> _pumpAt(
  WidgetTester tester,
  Size size,
  Widget child, {
  double textScale = 1.0,
  MolStrPreset preset = MolStrPreset.nightInk,
  MolStrFont font = MolStrFont.inter,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      theme: MolStrTheme.forPreset(preset, font),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: inner!,
      ),
      home: child,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final priv = List.filled(32, '11').join();
  final pubkey = bip340.getPublicKey(priv);
  final npub = Nip19.npubFromHex(pubkey);
  final identity = Identity(pubkey: pubkey, npub: npub);

  const sampleMonero =
      '47MejNNfkM939AbAsaNMWX3Scf87G5LzLPoFfaDsV8oiLhyj3CrMxGDebVKN6JLz38aJJjucDr9fBUZAMtVknmGPGUZM6LX';

  testWidgets(
      'Follow system light mode resolves to light Paper theme with dark foreground',
      (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    final theme = MolStrTheme.forPreset(MolStrPreset.system, MolStrFont.inter);
    expect(theme.brightness, Brightness.light);
    expect(theme.colorScheme.onSurface, const Color(0xFF21172E));
    expect(theme.scaffoldBackgroundColor, const Color(0xFFFAF7F2));
  });

  testWidgets(
      'All presets and fonts build valid Themes with tabular mono tokens',
      (tester) async {
    for (final preset in MolStrPreset.values) {
      for (final font in MolStrFont.values) {
        final theme = MolStrTheme.forPreset(preset, font);
        final tokens = theme.extension<AppDesignTokens>();
        expect(tokens, isNotNull);
        expect(tokens!.mono.fontFeatures,
            contains(const FontFeature.tabularFigures()));
      }
    }
  });

  testWidgets(
      'AdaptiveShell keeps MolStr brand title unclipped on 320px compact phone at 1.24x scale',
      (tester) async {
    await _pumpAt(
      tester,
      const Size(320, 640),
      textScale: 1.24,
      AdaptiveShell(
        labels: molstrTabLabels,
        icons: molstrTabIcons,
        unreadCounts: const [0, 0, 3, 12, 0, 0, 0, 0],
        currentIndex: MolStrTab.notifications.index,
        bottomNavSelectedIndex: 3,
        onDestinationSelected: (_) {},
        body: const SizedBox.expand(),
        torEnabled: false,
        relays: const ['wss://a.example', 'wss://b.example'],
        onOpenRelaySettings: () {},
        onCompose: () {},
      ),
    );

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('MolStr'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Notifications'),
      ),
      findsOneWidget,
    );
    expect(find.text('Tor Off · 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'AdaptiveShell NavigationRail does not overflow on short desktop window (900x420)',
      (tester) async {
    await _pumpAt(
      tester,
      const Size(900, 420),
      AdaptiveShell(
        labels: molstrTabLabels,
        icons: molstrTabIcons,
        unreadCounts: const [0, 0, 0, 0, 0, 0, 0, 0],
        currentIndex: 0,
        bottomNavSelectedIndex: 0,
        onDestinationSelected: (_) {},
        body: const SizedBox.expand(),
        torEnabled: true,
        relays: const ['wss://a.example'],
        onOpenRelaySettings: () {},
        onCompose: () {},
      ),
    );

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('Tor enabled'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'MoneroWalletSection Copy/Edit/Remove buttons wrap without overflow on 320px phone',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final kind0 = NostrEvent.sign(
      privateKeyHex: priv,
      kind: 0,
      content: jsonEncode({'name': 'Alice', 'monero_address': sampleMonero}),
      createdAt: 1700000000,
    );
    final relayService = _FakeRelayService(preferences: prefs, events: [kind0]);
    final idService = IdentityService(
      storage: _MemorySecureStorage({
        'molstr.active.pubkey': pubkey,
        'molstr.nsec.$pubkey': priv,
      }),
    );

    await _pumpAt(
      tester,
      const Size(320, 640),
      textScale: 1.24,
      Scaffold(
        body: MoneroWalletSection(
          identityService: idService,
          relayService: relayService,
          relays: const ['wss://relay.example'],
        ),
      ),
    );

    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);
    expect(find.text(sampleMonero), findsOneWidget);
    expect(tester.widget<MolStrQrBox>(find.byType(MolStrQrBox)).data,
        sampleMonero);
    expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'))
            .onPressed,
        isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'invalid saved Monero address remains editable but has no QR or enabled copy',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final kind0 = NostrEvent.sign(
      privateKeyHex: priv,
      kind: 0,
      content: jsonEncode({'name': 'Alice', 'monero_address': '4${'A' * 94}'}),
      createdAt: 1700000000,
    );
    final relayService = _FakeRelayService(preferences: prefs, events: [kind0]);
    final idService = IdentityService(
      storage: _MemorySecureStorage({
        'molstr.active.pubkey': pubkey,
        'molstr.nsec.$pubkey': priv,
      }),
    );

    await _pumpAt(
      tester,
      const Size(320, 640),
      textScale: 1.24,
      Scaffold(
        body: MoneroWalletSection(
          identityService: idService,
          relayService: relayService,
          relays: const ['wss://relay.example'],
        ),
      ),
    );

    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);
    expect(find.text('4${'A' * 94}'), findsOneWidget);
    expect(find.textContaining('Saved address failed'), findsOneWidget);
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'))
            .onPressed,
        isNull);
    expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Edit'))
            .onPressed,
        isNotNull);
    expect(
        tester
            .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Remove'))
            .onPressed,
        isNotNull);
    // Reading/rendering must not rewrite the profile supplied by the relay.
    expect(jsonDecode(kind0.content)['monero_address'], '4${'A' * 94}');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'WalletPage Lightning and Monero tabs render cleanly without overflow',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final relayService = _FakeRelayService(preferences: prefs);
    final idService = IdentityService(storage: _MemorySecureStorage());

    await _pumpAt(
      tester,
      const Size(360, 640),
      Scaffold(
        body: WalletPage(
          identityService: idService,
          relayService: relayService,
          relays: const ['wss://relay.example'],
        ),
      ),
    );

    expect(find.text('Lightning'), findsOneWidget);
    expect(find.text('Monero'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    testWidgets(
        'SettingsPage $platform expands multi-line descriptions without clipping and renders font scale options',
        (tester) async {
      // Do not reuse an asset future tied to another test's fake-time zone.
      rootBundle.clear();
      PackageInfo.setMockInitialValues(
          appName: 'MolStr',
          packageName: 'com.example.molstr',
          version: '4.2.3',
          buildNumber: '45',
          buildSignature: '');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final relayService = _FakeRelayService(preferences: prefs);
      final idService = _FixedIdentity(identity);
      final torService = TorProxyService(preferences: prefs);

      await _pumpAt(
        tester,
        const Size(320, 720),
        textScale: 1.24,
        preset: MolStrPreset.paper,
        Scaffold(
          body: SettingsPage(
            preset: MolStrPreset.paper,
            font: MolStrFont.atkinson,
            fontScale: MolStrFontScale.large,
            onPresetChanged: (_) async {},
            onFontChanged: (_) async {},
            onFontScaleChanged: (_) async {},
            relays: const ['wss://relay.example'],
            onAddRelay: (_) async {},
            onRemoveRelay: (_) async {},
            onResetRelays: () async {},
            loadImages: false,
            onLoadImagesChanged: (_) async {},
            onOpenTools: () {},
            onOpenDmRelays: () {},
            identityService: idService,
            relayService: relayService,
            torProxyService: torService,
            preferences: prefs,
            selectedRelays: const ['wss://relay.example'],
          ),
        ),
      );

      await tester.scrollUntilVisible(
        find.text('Text size'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Text size'), findsOneWidget);
      expect(find.text('Extra large'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Appearance preview'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Sample note · not published'), findsOneWidget);
      expect(
          find.text('Paper · Atkinson Hyperlegible · Large'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Load remote images'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Avatars, banners and note images are fetched from the hosts '
          'storing them. They will see your IP address.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('Licence'), 250,
          scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('Version'));
      await tester.pumpAndSettle();
      expect(
          find.text(AppBuildIdentity.current().describeInstalledBuild(
              version: '4.2.3',
              buildNumber: '45',
              installedAppName: 'MolStr',
              packageMetadata: 'com.example.molstr')),
          findsOneWidget);
      if (platform == TargetPlatform.linux) {
        expect(find.textContaining('share this user’s MolStr data and keyring'),
            findsOneWidget);
      }
      expect(find.text('Contributors'), findsOneWidget);
      expect(find.text('Source code'), findsOneWidget);
      expect(find.text('Adexbafo\nMolStr Agent Mode'), findsOneWidget);
      await tester.ensureVisible(find.text('Licence'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Licence'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Allow the asset FutureBuilder's real IO to finish outside fake time.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.text('MolStr MIT licence'), findsOneWidget);
      final licenceText =
          tester.widget<SelectableText>(find.byType(SelectableText));
      expect(licenceText.data, contains('THE SOFTWARE IS PROVIDED "AS IS"'));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Private feedback'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Private feedback'));
      await tester.pumpAndSettle();
      final profile =
          tester.widget<UserProfilePage>(find.byType(UserProfilePage));
      expect(profile.pubkey, Nip19.hexFromNpub(molstrFeedbackNpub));
      expect(find.text('Message'), findsOneWidget);
      expect(find.byType(NoteComposerPage), findsNothing);
      await tester.tap(find.text('Message'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final chat = tester.widget<ChatPage>(find.byType(ChatPage));
      expect(chat.partnerPubkey, Nip19.hexFromNpub(molstrFeedbackNpub));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets(
      'DiscoverPage constrains long hex tags inside trending chips without overflow',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const longHexTag = '0123456789abcdef0123456789abcd';
    final event = NostrEvent.sign(
      privateKeyHex: priv,
      kind: 1,
      content: 'Tagged note',
      tags: [
        ['t', longHexTag],
      ],
      createdAt: 1700000000,
    );
    final relayService = _FakeRelayService(preferences: prefs, events: [event]);

    await _pumpAt(
      tester,
      const Size(320, 640),
      Scaffold(
        body: DiscoverPage(
          relayService: relayService,
          relays: const ['wss://relay.example'],
          loadImages: false,
        ),
      ),
    );

    final chip = find.text('#$longHexTag · 1');
    expect(chip, findsOneWidget);
    await tester.scrollUntilVisible(
      chip,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(find.text('#$longHexTag'), findsOneWidget);
    final filter = tester.widget<FilterChip>(
        find.widgetWithText(FilterChip, 'Hide no-profile accounts'));
    expect(filter.visualDensity, VisualDensity.compact);
    expect(filter.materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'HomeFeedPage renders filter chips and bottom FAB clearance without overflow on 340px phone',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final note = NostrEvent.sign(
      privateKeyHex: priv,
      kind: 1,
      content: 'Hello #molstr world!',
      createdAt: 1700000000,
    );
    final relayService = _FakeRelayService(
      preferences: prefs,
      feedResult: FeedResult(
        notes: [note],
        profiles: {
          pubkey: ProfileMetadata(
            pubkey: pubkey,
            name: 'Alice',
            createdAt: 1700000000,
          ),
        },
        noteRelays: {
          note.id: {'wss://relay.example'},
        },
        connectedRelays: const ['wss://relay.example'],
        failedRelays: const [],
      ),
    );
    final interactions = Interactions(
      identityService: IdentityService(storage: _MemorySecureStorage()),
      relayService: relayService,
      relays: const ['wss://relay.example'],
      preferences: prefs,
      canSign: false,
    );

    await _pumpAt(
      tester,
      const Size(340, 640),
      InteractionsScope(
        interactions: interactions,
        child: Scaffold(
          body: HomeFeedPage(
            relays: const ['wss://relay.example'],
            relayService: relayService,
            onOpenRelaySettings: () {},
            loadImages: false,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Connect & load recent notes'));
    await tester.pumpAndSettle();

    expect(find.text('Hide replies'), findsOneWidget);
    expect(find.text('Named authors only'), findsOneWidget);
    expect(find.text('Web of Trust only'), findsOneWidget);
    expect(find.text('Hide repeated notes'), findsOneWidget);
    expect(find.textContaining('Hello '), findsOneWidget);

    final listView = tester.widget<ListView>(find.byType(ListView));
    expect((listView.padding as EdgeInsets).bottom, greaterThanOrEqualTo(80));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'NotificationsPage, MessagesPage, ProfilePage, and NoteComposerPage render cleanly at 320px',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final relayService = _FakeRelayService(preferences: prefs);
    final idService = IdentityService(storage: _MemorySecureStorage());
    final interactions = Interactions(
      identityService: idService,
      relayService: relayService,
      relays: const ['wss://relay.example'],
      preferences: prefs,
      canSign: false,
    );

    await _pumpAt(
      tester,
      const Size(320, 640),
      Scaffold(
        body: NotificationsPage(
          relayService: relayService,
          relays: const ['wss://relay.example'],
          pubkey: pubkey,
          loadImages: false,
        ),
      ),
    );
    expect(find.text('No notifications yet'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _pumpAt(
      tester,
      const Size(320, 640),
      Scaffold(
        body: MessagesPage(
          identityService: idService,
          relayService: relayService,
          relays: const ['wss://relay.example'],
          pubkey: pubkey,
          loadImages: false,
        ),
      ),
    );
    expect(find.text('New message'), findsOneWidget);
    expect(find.text('Load messages'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _pumpAt(
      tester,
      const Size(320, 640),
      InteractionsScope(
        interactions: interactions,
        child: Scaffold(
          body: ProfilePage(
            identity: identity,
            identityService: idService,
            relayService: relayService,
            relays: const ['wss://relay.example'],
            loadImages: false,
            onRemoveIdentity: () {},
            onAccountsChanged: () {},
          ),
        ),
      ),
    );
    expect(find.text('Notes (0)'), findsOneWidget);
    expect(find.text('Polls (0)'), findsOneWidget);
    expect(find.text('Replies (0)'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _pumpAt(
      tester,
      const Size(320, 640),
      NoteComposerPage(
        identityService: idService,
        relayService: relayService,
        relays: const ['wss://relay.example'],
      ),
    );
    expect(find.text('0 chars'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
