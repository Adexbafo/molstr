import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/retained_profiles.dart';
import 'package:molstr/core/nostr/relay_service.dart';

NostrEvent profile(int at, String name) => NostrEvent.sign(
    privateKeyHex: '1' * 64,
    kind: 0,
    createdAt: at,
    content: jsonEncode({'name': name}));
void main() {
  test('retains signed metadata across restart and empty/offline relay set',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final newest = profile(200, 'newest');
    final cache = RetainedProfiles(prefs);
    await cache.retain([newest]);
    await cache.retain([profile(100, 'older')]);
    final relays = RelayService(preferences: prefs);
    expect(relays.retainedDisplayProfiles([newest.pubkey])[newest.pubkey]?.name,
        'newest');
    expect(
        (await relays.fetchDisplayProfiles([], [newest.pubkey]))[newest.pubkey]
            ?.name,
        'newest');
  });
  test('forged and corrupt cache entries never become displayed profiles',
      () async {
    final valid = profile(200, 'valid');
    final forged = valid.toJson()..['content'] = '{"name":"forged"}';
    SharedPreferences.setMockInitialValues({
      RetainedProfiles.storageKey: jsonEncode([forged])
    });
    final prefs = await SharedPreferences.getInstance();
    expect(RetainedProfiles(prefs).read([valid.pubkey]), isEmpty);
    await prefs.setString(RetainedProfiles.storageKey, 'not json');
    expect(RetainedProfiles(prefs).read([valid.pubkey]), isEmpty);
    final cache = RetainedProfiles(prefs);
    await cache.retain([valid]);
    expect(cache.read([valid.pubkey])[valid.pubkey]?.name, 'valid');
  });
  test('equal timestamp uses lower signed event ID consistently', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final a = profile(300, 'a');
    final b = profile(300, 'b');
    final preferred = a.id.compareTo(b.id) < 0 ? a : b;
    final cache = RetainedProfiles(prefs);
    await cache.retain([a, b]);
    expect(cache.read([a.pubkey])[a.pubkey]?.name,
        ProfileMetadata.fromKind0(preferred)?.name);
  });
}
