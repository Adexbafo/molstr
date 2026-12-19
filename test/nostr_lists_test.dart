import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/nostr_lists.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final noteId = List.filled(32, 'ab').join();
  final otherId = List.filled(32, 'cd').join();

  test('adding a note keeps every unrelated tag', () {
    final tags = [
      ['t', 'nostr'],
      ['a', '30023:abc:article'],
      ['e', otherId],
    ];
    final next = toggleEventTag(tags, noteId, add: true);

    expect(next, hasLength(4));
    expect(next, contains(equals(['t', 'nostr'])));
    expect(next, contains(equals(['a', '30023:abc:article'])));
    expect(eventIdsIn(next), containsAll([noteId, otherId]));
  });

  test('removing a note removes only that note', () {
    final tags = [
      ['e', noteId],
      ['e', otherId],
    ];
    final next = toggleEventTag(tags, noteId, add: false);

    expect(eventIdsIn(next), {otherId});
  });

  test('adding the same note twice does not duplicate it', () {
    final once = toggleEventTag(const [], noteId, add: true);
    final twice = toggleEventTag(once, noteId, add: true);

    expect(twice, hasLength(1));
  });

  test('mute-list public keys preserve unrelated tags and are deduplicated',
      () {
    final pubkey = List.filled(32, 'ef').join();
    final tags = [
      ['e', noteId],
      ['p', otherId],
    ];
    final once = togglePubkeyTag(tags, pubkey, add: true);
    final twice = togglePubkeyTag(once, pubkey, add: true);

    expect(twice, hasLength(3));
    expect(twice, contains(equals(['e', noteId])));
    expect(pubkeysIn(twice), {otherId, pubkey});
    expect(
      pubkeysIn(togglePubkeyTag(twice, pubkey, add: false)),
      {otherId},
    );
  });

  test('mute-list update publishes a kind-10000 public-key tag', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final privateKey = List.filled(32, '01').join();
    final identityService = IdentityService(
      storage: _MemorySecureStorage(),
    );
    final identity =
        await identityService.saveIdentity(Nip19.nsecFromHex(privateKey));
    final relayService = _MemoryRelayService();
    final listService = NostrListService(
      identityService: identityService,
      relayService: relayService,
      preferences: preferences,
    );

    final result = await listService.toggle(
      kind: kMuteListKind,
      eventId: noteId,
      add: true,
      relays: const ['wss://relay.example'],
      tagName: 'p',
    );

    expect(result, ListUpdateResult.published);
    expect(relayService.publishedEvent?.kind, kMuteListKind);
    expect(pubkeysIn(relayService.publishedEvent!.tags), {noteId});
    expect(
      listService.cachedIds(identity.pubkey, kMuteListKind, tagName: 'p'),
      {noteId},
    );
  });

  test(
      'mute caches separate user and note references and ignore ambiguous legacy cache',
      () async {
    final me = 'ab' * 32;
    SharedPreferences.setMockInitialValues({
      'molstr.lists.v1.10000.$me': [noteId],
      'molstr.lists.v1.10000.p.$me': [otherId],
      'molstr.lists.v1.10000.e.$me': [noteId],
    });
    final preferences = await SharedPreferences.getInstance();
    final lists = NostrListService(
      identityService: IdentityService(storage: _MemorySecureStorage()),
      relayService: _MemoryRelayService(),
      preferences: preferences,
    );
    expect(lists.cachedIds(me, kMuteListKind), {noteId});
    expect(lists.cachedIds(me, kMuteListKind, tagName: 'p'), {otherId});
    expect(lists.cachedIds('cd' * 32, kMuteListKind), isEmpty);
  });

  test('invalid references are rejected before signer or network access',
      () async {
    SharedPreferences.setMockInitialValues({});
    final lists = NostrListService(
      identityService: IdentityService(storage: _MemorySecureStorage()),
      relayService: _MemoryRelayService(),
      preferences: await SharedPreferences.getInstance(),
    );
    expect(
        await lists.toggle(
            kind: kMuteListKind,
            eventId: 'invalid',
            add: true,
            relays: const []),
        ListUpdateResult.rejected);
    expect(
        await lists.toggle(
            kind: kMuteListKind,
            eventId: noteId,
            tagName: 'a',
            add: true,
            relays: const []),
        ListUpdateResult.rejected);
  });

  test('private items round-trip when encrypted to your own key', () async {
    final key = List.filled(32, '1a').join();
    final pub = bip340.getPublicKey(key);

    final content = await encryptPrivateTags([
      ['e', noteId],
    ], key, pub);
    final back = await decryptPrivateTags(content, key, pub);

    expect(back, [
      ['e', noteId],
    ]);
  });

  test('older NIP-04 list content is reported as unreadable', () async {
    final key = List.filled(32, '1a').join();
    final pub = bip340.getPublicKey(key);

    expect(await decryptPrivateTags('abc==?iv=def==', key, pub), isNull);
  });
}

class _MemorySecureStorage extends FlutterSecureStorage {
  final data = <String, String>{};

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
      data[key];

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
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

class _MemoryRelayService extends RelayService {
  NostrEvent? publishedEvent;

  @override
  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async =>
      RelayQueryResult(events: const [], respondingRelays: relays.length);

  @override
  Future<Map<String, String>> publishEvent(
    NostrEvent event,
    List<String> relays, {
    Duration timeout = const Duration(seconds: 5),
    void Function(String relay, String status)? onRelayResult,
  }) async {
    publishedEvent = event;
    return {for (final relay in relays) relay: 'ok'};
  }
}
