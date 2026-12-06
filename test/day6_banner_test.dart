import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/interactions.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/profile/user_profile_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Identity extends IdentityService {
  @override
  Future<Identity?> currentIdentity() async => null;
}

class _Relay extends RelayService {
  _Relay(this.profile);
  final ProfileMetadata profile;
  @override
  Future<FeedResult> fetchFeed(List<String> relays,
          {int limit = 20,
          void Function(String)? onStatus,
          List<String>? authors}) async =>
      FeedResult(
        notes: const [],
        profiles: {profile.pubkey: profile},
        noteRelays: const {},
        connectedRelays: const [],
        failedRelays: const [],
      );
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      const RelayQueryResult(events: [], respondingRelays: 1);
}

void main() {
  testWidgets('user profile banner respects the image privacy setting',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final profile = ProfileMetadata(
        pubkey: 'a' * 64,
        createdAt: 1,
        displayName: 'Alice',
        banner: 'https://example.test/banner.jpg');
    final interactions = Interactions(
        identityService: _Identity(),
        relayService: _Relay(profile),
        relays: const [],
        preferences: prefs,
        canSign: false);
    Widget page(bool loadImages) => MaterialApp(
        home: UserProfilePage(
            pubkey: profile.pubkey,
            interactions: interactions,
            loadImages: loadImages));
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    bool isBanner(Widget w) =>
        w is Image &&
        w.image is NetworkImage &&
        (w.image as NetworkImage).url == profile.banner;
    expect(find.byWidgetPredicate(isBanner), findsOneWidget);
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate(isBanner), findsNothing);
  });
}
