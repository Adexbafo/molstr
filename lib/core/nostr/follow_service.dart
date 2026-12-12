import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'identity_service.dart';
import 'nostr_event.dart';
import 'relay_service.dart';

enum FollowUpdateResult { published, noIdentity, unknownState, rejected }

class FollowService {
  FollowService({
    required this.identityService,
    required this.relayService,
    required this.preferences,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final SharedPreferences preferences;

  static const _followsKey = 'molstr.follows.v2.';
  static final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

  Set<String> cachedFollows(String me) =>
      (preferences.getStringList('$_followsKey$me') ?? []).toSet();

  Future<void> _cache(String me, Set<String> follows) =>
      preferences.setStringList('$_followsKey$me', follows.toList());

  bool isFollowing(String me, String target) =>
      cachedFollows(me).contains(target.toLowerCase());

  Future<({NostrEvent? latest, bool known})> _loadLatestFollowEvent(
    String me,
    List<String> relays,
  ) async {
    final normalizedMe = me.trim().toLowerCase();
    if (!_hex64.hasMatch(normalizedMe) || relays.isEmpty) {
      return (latest: null, known: false);
    }

    final query = await relayService.queryEvents(
      {
        'kinds': [3],
        'authors': [normalizedMe],
        'limit': 5,
      },
      relays,
    );

    if (!query.reachedRelay) return (latest: null, known: false);

    NostrEvent? latest;
    for (final event in query.events) {
      if (event.kind != 3 || event.pubkey != normalizedMe) continue;
      if (latest == null || isPreferredReplaceableEvent(event, latest)) {
        latest = event;
      }
    }

    if (latest == null) {
      final hasLocalCache = cachedFollows(me).isNotEmpty;
      if (hasLocalCache) {
        return (latest: null, known: query.respondingRelays >= relays.length);
      }
      final quorum = (relays.length ~/ 2) + 1;
      return (latest: null, known: query.respondingRelays >= quorum);
    }

    return (latest: latest, known: true);
  }

  /// Returns null when the follow list cannot be established:
  /// no relay answered, or none held a list while existing local follows could
  /// not be confirmed across relays.
  Future<Set<String>?> syncFollows(String me, List<String> relays) async {
    final loaded = await _loadLatestFollowEvent(me, relays);
    if (!loaded.known) return null;

    final latest = loaded.latest;
    if (latest == null) {
      await _cache(me, <String>{});
      return <String>{};
    }

    final follows = <String>{
      for (final tag in latest.tags)
        if (tag.length >= 2 &&
            tag[0] == 'p' &&
            _hex64.hasMatch(tag[1].toLowerCase()))
          tag[1].toLowerCase(),
    };
    await _cache(me, follows);
    return follows;
  }

  Future<FollowUpdateResult> setFollow({
    required String target,
    required bool follow,
    required List<String> relays,
  }) async {
    final me = await identityService.currentIdentity();
    if (me == null) return FollowUpdateResult.noIdentity;

    final targetKey = target.trim().toLowerCase();
    if (!_hex64.hasMatch(targetKey)) return FollowUpdateResult.rejected;

    // Single relay round-trip fetches both the authoritative follow set and
    // existing relay/petname tag hints.
    final loaded = await _loadLatestFollowEvent(me.pubkey, relays);
    if (!loaded.known) return FollowUpdateResult.unknownState;

    final latest = loaded.latest;
    final current = <String>{};
    final hints = <String, List<String>>{};
    final nonPTags = <List<String>>[];

    if (latest != null) {
      for (final tag in latest.tags) {
        if (tag.length >= 2 && tag[0] == 'p') {
          final pk = tag[1].toLowerCase();
          if (_hex64.hasMatch(pk)) {
            current.add(pk);
            hints.putIfAbsent(pk, () => tag.skip(2).toList(growable: false));
          }
        } else if (tag.isNotEmpty) {
          nonPTags.add(List<String>.from(tag));
        }
      }
    }

    final next = Set<String>.from(current);
    if (follow) {
      next.add(targetKey);
    } else {
      next.remove(targetKey);
    }

    final event = await identityService.signEvent(
      kind: 3,
      content: latest?.content ?? '',
      tags: [
        ...nonPTags,
        for (final pk in next)
          [
            'p',
            pk,
            ...(hints[pk] ?? const <String>['']),
          ],
      ],
    );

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
    if (ok == 0) return FollowUpdateResult.rejected;

    await _cache(me.pubkey, next);
    return FollowUpdateResult.published;
  }
}
