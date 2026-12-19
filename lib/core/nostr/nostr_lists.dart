// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';

import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:shared_preferences/shared_preferences.dart';

import 'identity_service.dart';
import 'nostr_event.dart';
import 'relay_service.dart';
import 'safe_json.dart';

/// NIP-51 pinned notes. Public; shown on the owner's profile.
const int kPinListKind = 10001;

/// NIP-51 mute list.
const int kMuteListKind = 10000;

/// NIP-51 bookmarks. MolStr stores its own items privately (encrypted).
const int kBookmarkListKind = 10003;

enum ListUpdateResult {
  published,
  noIdentity,
  unknownState,
  unreadable,
  rejected
}

/// Returns [tags] with `['e', eventId]` added or removed.
/// Every other tag is kept unchanged, including ones from other clients.
List<List<String>> toggleEventTag(
  List<List<String>> tags,
  String eventId, {
  required bool add,
}) =>
    _toggleReferenceTag(tags, 'e', eventId, add: add);

List<List<String>> togglePubkeyTag(
  List<List<String>> tags,
  String pubkey, {
  required bool add,
}) =>
    _toggleReferenceTag(tags, 'p', pubkey, add: add);

List<List<String>> _toggleReferenceTag(
  List<List<String>> tags,
  String tagName,
  String value, {
  required bool add,
}) {
  final normalized = value.toLowerCase();
  final kept = <List<String>>[
    for (final tag in tags)
      if (!(tag.length >= 2 &&
          tag[0] == tagName &&
          tag[1].toLowerCase() == normalized))
        List<String>.of(tag),
  ];
  if (add) kept.add([tagName, normalized]);
  return kept;
}

/// The note ids referenced by `e` tags.
Set<String> eventIdsIn(List<List<String>> tags) =>
    _referenceValuesIn(tags, 'e');

/// The public keys referenced by `p` tags.
Set<String> pubkeysIn(List<List<String>> tags) => _referenceValuesIn(tags, 'p');

Set<String> _referenceValuesIn(List<List<String>> tags, String tagName) => {
      for (final tag in tags)
        if (tag.length >= 2 && tag[0] == tagName) tag[1].toLowerCase(),
    };

/// Encrypts private list items to the owner's own key (NIP-44).
Future<String> encryptPrivateTags(
  List<List<String>> tags,
  String privateKeyHex,
  String pubkeyHex,
) {
  return nip44.Nip44.encryptMessage(jsonEncode(tags), privateKeyHex, pubkeyHex);
}

/// Decrypts private list items. Returns null if the content cannot be read,
/// for example a list encrypted with the older NIP-04 format.
Future<List<List<String>>?> decryptPrivateTags(
  String content,
  String privateKeyHex,
  String pubkeyHex,
) async {
  if (content.contains('?iv=')) return null; // NIP-04, not supported yet.
  try {
    final plain =
        await nip44.Nip44.decryptMessage(content, privateKeyHex, pubkeyHex);
    return parsePrivateTags(plain);
  } catch (_) {
    return null;
  }
}

List<List<String>>? parsePrivateTags(String plain) {
  try {
    final decoded = safeJsonDecode(plain);
    if (decoded is! List) return null;
    final tags = <List<String>>[];
    for (final tag in decoded) {
      if (tag is! List) return null;
      tags.add([for (final item in tag) '$item']);
    }
    return tags;
  } catch (_) {
    return null;
  }
}

class NostrListService {
  NostrListService({
    required this.identityService,
    required this.relayService,
    required this.preferences,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final SharedPreferences preferences;

  static const _cachePrefix = 'molstr.lists.v1.';

  String _key(String me, int kind, String tagName) => kind == kMuteListKind
      ? '$_cachePrefix$kind.$tagName.$me'
      : '$_cachePrefix$kind.$me';

  /// Ids MolStr last saw in this list, for drawing icons without a network call.
  Set<String> cachedIds(String me, int kind, {String tagName = 'e'}) =>
      (preferences.getStringList(_key(me, kind, tagName)) ?? const []).toSet();

  Future<void> _cache(String me, int kind, Set<String> ids,
          {String tagName = 'e'}) =>
      preferences.setStringList(_key(me, kind, tagName), ids.toList());

  /// Newest copy of the list. `known` is false when the relays could not
  /// confirm what the list contains, so it must not be overwritten.
  Future<({NostrEvent? event, bool known})> _loadLatest(
    String me,
    int kind,
    List<String> relays,
  ) async {
    final query = await relayService.queryEvents(
      {
        'kinds': [kind],
        'authors': [me],
        'limit': 5,
      },
      relays,
    );
    if (!query.reachedRelay) return (event: null, known: false);

    NostrEvent? latest;
    final normalizedMe = me.toLowerCase();
    for (final e in query.events) {
      if (e.kind != kind || e.pubkey != normalizedMe) continue;
      if (latest == null || isPreferredReplaceableEvent(e, latest)) {
        latest = e;
      }
    }

    if (latest == null) {
      final hasLocalItems = cachedIds(me, kind).isNotEmpty ||
          cachedIds(me, kind, tagName: 'p').isNotEmpty ||
          (preferences.getStringList('$_cachePrefix$kind.$me') ?? const [])
              .isNotEmpty;
      if (hasLocalItems) {
        return (event: null, known: query.respondingRelays >= relays.length);
      }
      final quorum = (relays.length ~/ 2) + 1;
      return (event: null, known: query.respondingRelays >= quorum);
    }
    return (event: latest, known: true);
  }

  /// Reads the list from relays and refreshes the local cache.
  /// Returns null if the list could not be confirmed.
  Future<Set<String>?> sync({
    required int kind,
    required List<String> relays,
    String tagName = 'e',
  }) async {
    final me = await identityService.currentIdentity();
    if (me == null) return null;

    final state = await _loadLatest(me.pubkey, kind, relays);
    if (!state.known) return null;

    final latest = state.event;
    if (latest == null) {
      await _cache(me.pubkey, kind, <String>{}, tagName: tagName);
      return <String>{};
    }

    final ids = _referenceValuesIn(latest.tags, tagName);
    if (latest.content.isNotEmpty) {
      try {
        final plain = me.type == IdentityType.amber
            ? await identityService.tryAmberDecryptNip44(
                ciphertext: latest.content,
                senderPubkey: me.pubkey,
                expectedPubkey: me.pubkey,
              )
            : await identityService.decryptNip44(
                ciphertext: latest.content,
                senderPubkey: me.pubkey,
              );
        final hidden = plain == null ? null : parsePrivateTags(plain);
        if (hidden == null) return null;
        ids.addAll(_referenceValuesIn(hidden, tagName));
      } catch (_) {
        // Do not replace a private cache with an incomplete public subset.
        return null;
      }
    }

    await _cache(me.pubkey, kind, ids, tagName: tagName);
    return ids;
  }

  /// Adds or removes one list reference. With [private] true it is stored in
  /// the encrypted part of the list; otherwise in the public tags.
  Future<ListUpdateResult> toggle({
    required int kind,
    required String eventId,
    required bool add,
    required List<String> relays,
    bool private = false,
    String tagName = 'e',
  }) async {
    if ((tagName != 'e' && tagName != 'p') ||
        !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(eventId)) {
      return ListUpdateResult.rejected;
    }
    final me = await identityService.currentIdentity();
    if (me == null) return ListUpdateResult.noIdentity;
    if (!await identityService.canSignCurrentIdentity()) {
      return ListUpdateResult.noIdentity;
    }

    final state = await _loadLatest(me.pubkey, kind, relays);
    if (!state.known) return ListUpdateResult.unknownState;

    final latest = state.event;
    var publicTags = <List<String>>[
      for (final tag in latest?.tags ?? const <List<String>>[])
        List<String>.of(tag),
    ];
    var privateTags = <List<String>>[];

    if (latest != null && latest.content.isNotEmpty) {
      List<List<String>>? hidden;
      try {
        final plain = await identityService.decryptNip44(
          ciphertext: latest.content,
          senderPubkey: me.pubkey,
        );
        hidden = plain == null ? null : parsePrivateTags(plain);
      } catch (_) {
        hidden = null;
      }
      if (hidden == null) return ListUpdateResult.unreadable;
      privateTags = hidden;
    }

    // Remove from both parts, then add to the chosen part.
    publicTags = _toggleReferenceTag(publicTags, tagName, eventId, add: false);
    privateTags =
        _toggleReferenceTag(privateTags, tagName, eventId, add: false);
    if (add) {
      if (private) {
        privateTags =
            _toggleReferenceTag(privateTags, tagName, eventId, add: true);
      } else {
        publicTags =
            _toggleReferenceTag(publicTags, tagName, eventId, add: true);
      }
    }

    final content = privateTags.isEmpty
        ? ''
        : await identityService.encryptNip44(
            plaintext: jsonEncode(privateTags),
            recipientPubkey: me.pubkey,
          );

    if ((await identityService.currentIdentity())?.pubkey != me.pubkey) {
      return ListUpdateResult.noIdentity;
    }
    final event = await identityService.signEvent(
      kind: kind,
      content: content,
      tags: publicTags,
    );

    if (event.pubkey != me.pubkey ||
        (await identityService.currentIdentity())?.pubkey != me.pubkey) {
      return ListUpdateResult.noIdentity;
    }
    final firstAccepted = Completer<int>();
    void onRelay(String relay, String status) {
      if (status == 'ok' && !firstAccepted.isCompleted) {
        firstAccepted.complete(1);
      }
    }

    final pending = relayService.publishEvent(
      event,
      relays,
      onRelayResult: onRelay,
    );
    unawaited(pending.then((results) {
      if (firstAccepted.isCompleted) return;
      final ok = results.values.where((value) => value == 'ok').length;
      firstAccepted.complete(ok);
    }, onError: (Object error, StackTrace stack) {
      if (!firstAccepted.isCompleted) {
        firstAccepted.completeError(error, stack);
      }
    }));

    final ok = await firstAccepted.future;
    if (ok == 0) return ListUpdateResult.rejected;

    await _cache(
      me.pubkey,
      kind,
      {
        ..._referenceValuesIn(publicTags, tagName),
        ..._referenceValuesIn(privateTags, tagName),
      },
      tagName: tagName,
    );
    return ListUpdateResult.published;
  }
}
