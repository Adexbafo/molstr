import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/profile/user_profile_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('other-user profile shows follow, mute, and share actions',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final identityService = IdentityService(storage: _MemorySecureStorage());
    final interactions = Interactions(
      identityService: identityService,
      relayService: RelayService(preferences: preferences),
      relays: const [],
      preferences: preferences,
      canSign: false,
    );
    final pubkey = bip340.getPublicKey(List.filled(32, '01').join());

    await tester.pumpWidget(
      MaterialApp(
        home: UserProfilePage(
          pubkey: pubkey,
          interactions: interactions,
          loadImages: false,
        ),
      ),
    );

    expect(find.text('Connect a key to follow'), findsOneWidget);
    expect(find.text('Mute'), findsOneWidget);
    expect(find.text('Share'), findsOneWidget);

    await tester.tap(find.text('Mute'));
    await tester.pump();
    expect(find.text('Connect a key in Profile to mute.'), findsOneWidget);
  });
}

class _MemorySecureStorage extends FlutterSecureStorage {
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
      null;
}
