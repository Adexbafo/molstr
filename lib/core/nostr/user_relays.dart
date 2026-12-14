import 'package:shared_preferences/shared_preferences.dart';

import '../network/tor_proxy_service.dart';
import 'identity_service.dart';
import 'nostr_event.dart';
import 'relay_service.dart';
import 'relay_url_policy.dart';

const int kRelayListKind = 10002;

class UserRelayList {
  const UserRelayList({
    required this.readRelays,
    required this.writeRelays,
    required this.updatedAt,
  });

  final List<String> readRelays;
  final List<String> writeRelays;
  final int updatedAt;

  bool get isEmpty => readRelays.isEmpty && writeRelays.isEmpty;

  /// Deduplicated list of relays appropriate for reading events from this
  /// user. If the author declared no read relays, their write relays are
  /// included so we can still find their notes.
  List<String> relaysForReading() {
    final combined = <String>{...writeRelays, ...readRelays};
    return combined.toList();
  }

  /// Deduplicated list of relays appropriate for sending events to reach
  /// this user. If the author declared no read relays, fall back to their
  /// write relays as a best effort.
  List<String> relaysForSending() {
    if (readRelays.isNotEmpty) return readRelays;
    return writeRelays;
  }
}

/// Parses a kind 10002 event. Untrusted peer relay lists are restricted
/// strictly to public `wss://` domain relays (and `.onion` only when
/// [allowOnion] is true); `ws://`, loopback, IP literals, credentials,
/// fragments, and internal hostnames are dropped.
UserRelayList parseRelayListEvent(
  NostrEvent event, {
  bool allowOnion = false,
}) {
  if (event.kind != kRelayListKind) {
    return UserRelayList(
      readRelays: const [],
      writeRelays: const [],
      updatedAt: event.createdAt,
    );
  }

  final read = <String>{};
  final write = <String>{};

  for (final tag in event.tags) {
    if (tag.length < 2 || tag[0] != 'r') continue;

    final normalized = tryNormalizeRemoteRelayUrl(
      tag[1],
      allowOnion: allowOnion,
    );
    if (normalized == null) continue;

    final marker = tag.length >= 3 ? tag[2].toLowerCase() : '';
    if (marker.isEmpty) {
      read.add(normalized);
      write.add(normalized);
    } else if (marker == 'read') {
      read.add(normalized);
    } else if (marker == 'write') {
      write.add(normalized);
    }
  }

  return UserRelayList(
    readRelays: read.toList(),
    writeRelays: write.toList(),
    updatedAt: event.createdAt,
  );
}

/// Chooses the newest verified kind 10002 event using deterministic NIP-01
/// `(created_at, id)` tie-breaking, optionally requiring [expectedAuthorPubkey].
UserRelayList? pickLatestRelayList(
  List<NostrEvent> events, {
  String? expectedAuthorPubkey,
  bool allowOnion = false,
}) {
  final expectedLower = expectedAuthorPubkey?.toLowerCase();
  NostrEvent? latest;
  for (final event in events) {
    if (event.kind != kRelayListKind) continue;
    if (expectedLower != null && event.pubkey.toLowerCase() != expectedLower) {
      continue;
    }
    if (latest == null || isPreferredReplaceableEvent(event, latest)) {
      latest = event;
    }
  }
  if (latest == null) return null;
  return parseRelayListEvent(latest, allowOnion: allowOnion);
}

class UserRelayService {
  UserRelayService({
    required this.relayService,
    required this.identityService,
    required this.preferences,
  });

  final RelayService relayService;
  final IdentityService identityService;
  final SharedPreferences preferences;

  static const _globalKey = 'molstr.relays.global';
  static const _cacheKeyPrefix = 'molstr.relays.user.';

  /// Default directory and high-availability relays used when the user has not
  /// customized global relays yet.
  static const List<String> defaultGlobalRelays = <String>[
    'wss://purplepag.es',
    'wss://relay.damus.io',
    'wss://relay.primal.net',
    'wss://nos.lol',
    'wss://relay.nos.social',
  ];

  static List<String> loadGlobalRelaysFrom(SharedPreferences preferences) {
    final stored = preferences.getStringList(_globalKey);
    final source = stored ?? defaultGlobalRelays;
    final allowOnion = TorProxyService.isTorRoutingActive;
    final cleaned = <String>[];
    final seen = <String>{};
    for (final raw in source) {
      final normalized = tryNormalizeRemoteRelayUrl(
        raw,
        allowOnion: allowOnion,
      );
      if (normalized != null && seen.add(normalized)) {
        cleaned.add(normalized);
      }
    }
    return cleaned;
  }

  List<String> loadGlobalRelays() => loadGlobalRelaysFrom(preferences);

  Future<void> saveGlobalRelays(List<String> relays) async {
    final cleaned = <String>[];
    final seen = <String>{};
    for (final raw in relays) {
      final normalized = tryNormalizeRemoteRelayUrl(raw, allowOnion: true);
      if (normalized != null && seen.add(normalized)) {
        cleaned.add(normalized);
      }
    }
    await preferences.setStringList(_globalKey, cleaned);
  }

  /// Returns the author's relay list using the broadest set of relays we
  /// currently know about: your selected relays plus your global relays.
  /// If no relay responds, returns null.
  Future<UserRelayList?> fetchRelayList({
    required String pubkey,
    required List<String> selectedRelays,
  }) async {
    final globalRelays =
        selectedRelays.isEmpty && preferences.getStringList(_globalKey) == null
            ? const <String>[]
            : loadGlobalRelays();
    final queryRelays = <String>{...selectedRelays, ...globalRelays};
    if (queryRelays.isEmpty) return null;

    final query = await relayService.queryEvents(
      {
        'kinds': [kRelayListKind],
        'authors': [pubkey.toLowerCase()],
        'limit': 5,
      },
      queryRelays.toList(),
    );

    if (!query.reachedRelay) return null;
    final list = pickLatestRelayList(
      query.events,
      expectedAuthorPubkey: pubkey,
      allowOnion: TorProxyService.isTorRoutingActive,
    );
    if (list != null) {
      await preferences.setStringList(
        '$_cacheKeyPrefix${pubkey.toLowerCase()}',
        [
          ...list.readRelays.map((r) => 'read\u0001$r'),
          ...list.writeRelays.map((r) => 'write\u0001$r'),
        ],
      );
    }
    return list;
  }

  /// Published list for [pubkey] from the local cache, if any.
  /// Re-validates cached entries against the active routing policy so tampered
  /// preferences or `.onion` entries while Tor is disabled are never returned.
  UserRelayList? cachedRelayList(String pubkey) {
    final entries =
        preferences.getStringList('$_cacheKeyPrefix${pubkey.toLowerCase()}');
    if (entries == null || entries.isEmpty) return null;

    final allowOnion = TorProxyService.isTorRoutingActive;
    final read = <String>{};
    final write = <String>{};
    for (final entry in entries) {
      final parts = entry.split('\u0001');
      if (parts.length != 2) continue;
      final normalized = tryNormalizeRemoteRelayUrl(
        parts[1],
        allowOnion: allowOnion,
      );
      if (normalized == null) continue;
      if (parts[0] == 'read') {
        read.add(normalized);
      } else if (parts[0] == 'write') {
        write.add(normalized);
      }
    }
    if (read.isEmpty && write.isEmpty) return null;
    return UserRelayList(
      readRelays: read.toList(),
      writeRelays: write.toList(),
      updatedAt: 0,
    );
  }

  /// Signs and publishes a kind 10002 event for the active identity.
  /// Returns relay URL -> status.
  Future<Map<String, String>> publishOwnRelayList({
    required List<String> readRelays,
    required List<String> writeRelays,
    required List<String> publishRelays,
  }) async {
    final me = await identityService.currentIdentity();
    if (me == null) {
      throw StateError('Connect a key in Profile to publish a relay list.');
    }
    if (publishRelays.isEmpty) {
      throw StateError('No relays are configured.');
    }

    String clean(String value) =>
        normalizeRemoteRelayUrl(value, allowOnion: true);

    final cleanedRead = <String>{};
    for (final r in readRelays) {
      cleanedRead.add(clean(r));
    }
    final cleanedWrite = <String>{};
    for (final r in writeRelays) {
      cleanedWrite.add(clean(r));
    }

    final tags = <List<String>>[];
    final both = cleanedRead.intersection(cleanedWrite);
    for (final url in both) {
      tags.add(['r', url]);
    }
    for (final url in cleanedRead.difference(both)) {
      tags.add(['r', url, 'read']);
    }
    for (final url in cleanedWrite.difference(both)) {
      tags.add(['r', url, 'write']);
    }

    final event = await identityService.signEvent(
      kind: kRelayListKind,
      content: '',
      tags: tags,
    );
    return relayService.publishEvent(event, publishRelays);
  }
}
