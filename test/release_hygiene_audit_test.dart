import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/notifications/system_notifier.dart';
import 'package:molstr/features/settings/settings_page.dart';
import 'package:molstr/features/settings/zap_verification_privacy_notice.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestIdentity extends IdentityService {
  _TestIdentity(this.account);
  final Identity account;

  @override
  Future<Identity?> currentIdentity() async => account;
}

void main() {
  test('resolveBolt11CargoBuildArgs enforces lock/toolchain pins and offline',
      () {
    final pkgRoot = Directory('packages/molstr_bolt11').absolute.uri;
    expect(
      resolveBolt11CargoBuildArgs(
        packageRoot: pkgRoot,
        environment: const {},
      ),
      ['--locked'],
    );
    expect(
      resolveBolt11CargoBuildArgs(
        packageRoot: pkgRoot,
        environment: const {'MOLSTR_CARGO_OFFLINE': '1'},
      ),
      ['--locked', '--offline'],
    );
    expect(
      resolveBolt11CargoBuildArgs(
        packageRoot: pkgRoot,
        environment: const {'CARGO_NET_OFFLINE': 'TRUE'},
      ),
      ['--locked', '--offline'],
    );

    final tempDir = Directory.systemTemp.createTempSync('molstr_bolt11_hook_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final rustDir = Directory('${tempDir.path}/rust')..createSync();

    // Missing Cargo.lock fails closed.
    File('${rustDir.path}/rust-toolchain.toml')
        .writeAsStringSync('[toolchain]\nchannel = "1.98.1"\n');
    expect(
      () => resolveBolt11CargoBuildArgs(
        packageRoot: tempDir.uri,
        environment: const {},
      ),
      throwsStateError,
    );

    // Missing rust-toolchain.toml fails closed.
    File('${rustDir.path}/rust-toolchain.toml').deleteSync();
    File('${rustDir.path}/Cargo.lock').writeAsStringSync('version = 4\n');
    expect(
      () => resolveBolt11CargoBuildArgs(
        packageRoot: tempDir.uri,
        environment: const {},
      ),
      throwsStateError,
    );
  });

  test('release signing, native packaging, and doc safety claims stay aligned',
      () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('VerifyReleaseSigning'));
    expect(gradle, contains('verifyReleaseSigning'));
    expect(gradle, contains('signingConfigs.findByName("release")'));
    expect(gradle, isNot(contains('signingConfigs.getByName("debug")')));

    final cargoToml =
        File('packages/molstr_bolt11/rust/Cargo.toml').readAsStringSync();
    expect(cargoToml, contains('lightning-invoice'));
    expect(cargoToml, contains('version = "=0.34.2"'));

    final toolchainToml = File(
      'packages/molstr_bolt11/rust/rust-toolchain.toml',
    ).readAsStringSync();
    expect(toolchainToml, contains('channel = "1.98.1"'));
    for (final target in [
      'aarch64-linux-android',
      'armv7-linux-androideabi',
      'x86_64-linux-android',
      'aarch64-unknown-linux-gnu',
      'x86_64-unknown-linux-gnu',
    ]) {
      expect(toolchainToml, contains(target));
    }

    final linuxCmake = File('linux/CMakeLists.txt').readAsStringSync();
    expect(linuxCmake, contains('native_assets/linux/'));
    expect(linuxCmake, contains(r'$ORIGIN/lib'));

    for (final docPath in ['README.md', 'docs/release-signing.md']) {
      final doc = File(docPath).readAsStringSync();
      final normalized = doc.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
      expect(normalized, isNot(contains('verify the invoice signature')));
      expect(doc, contains('inspectOutgoingZapInvoice'));
      expect(doc, contains('ZapProviderHttpsLookup'));
      expect(normalized, contains('the human payee'));
      expect(normalized, contains('settlement'));
      expect(normalized, contains('connected-wallet'));
    }
  });

  testWidgets(
      'SettingsPage discloses disabled zap notifications and privacy notice',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final pubkey = 'a' * 64;
    final identity = _TestIdentity(
      Identity(pubkey: pubkey, npub: Nip19.npubFromHex(pubkey)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(
            preset: MolStrPreset.paper,
            font: MolStrFont.atkinson,
            onPresetChanged: (_) async {},
            onFontChanged: (_) async {},
            relays: const ['wss://relay.example'],
            onAddRelay: (_) async {},
            onRemoveRelay: (_) async {},
            onResetRelays: () async {},
            onMergeRelays: (_) async => 0,
            loadImages: false,
            onLoadImagesChanged: (_) async {},
            onOpenTools: () {},
            onOpenDmRelays: () {},
            identityService: identity,
            relayService: RelayService(),
            torProxyService: TorProxyService(preferences: prefs),
            preferences: prefs,
            selectedRelays: const ['wss://relay.example'],
          ),
        ),
      ),
    );

    await tester.scrollUntilVisible(
      find.text('System notifications'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    if (SystemNotifier.isSupported) {
      expect(
        find.textContaining('Zap notifications remain disabled.'),
        findsOneWidget,
      );
    }

    await tester.scrollUntilVisible(
      find.byType(ZapVerificationPrivacyNotice),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.byType(ZapVerificationPrivacyNotice), findsOneWidget);
  });
}
