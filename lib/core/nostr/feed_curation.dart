import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import 'nostr_event.dart';
import 'relay_service.dart';
import 'safe_json.dart';
import 'user_relays.dart';

final _pubkeyPattern = RegExp(r'^[0-9a-f]{64}$');

String? _normalizePubkey(String? raw) {
  if (raw == null) return null;
  final lower = raw.trim().toLowerCase();
  return _pubkeyPattern.hasMatch(lower) ? lower : null;
}

/// Null means no matching list was observed. An empty list means a
/// matching kind-3 event was found but contained no valid follows.
List<String>? latestFollowKeys(
  Iterable<NostrEvent> verifiedEvents,
  String author,
) {
  final normalizedAuthor = _normalizePubkey(author);
  if (normalizedAuthor == null) return null;

  NostrEvent? latest;
  for (final event in verifiedEvents) {
    if (event.kind != 3 || event.pubkey.toLowerCase() != normalizedAuthor) {
      continue;
    }
    if (latest == null || isPreferredReplaceableEvent(event, latest)) {
      latest = event;
    }
  }

  if (latest == null) return null;

  final keys = <String>{};
  for (final tag in latest.tags) {
    if (tag.length < 2 || tag[0] != 'p') continue;
    final pk = _normalizePubkey(tag[1]);
    if (pk != null) keys.add(pk);
  }
  return keys.toList(growable: false);
}

List<String> _expansionAuthors(
  String viewer,
  Iterable<String> follows, {
  int maxAuthors = 40,
}) =>
    follows
        .map(_normalizePubkey)
        .whereType<String>()
        .where((key) => key != viewer)
        .toSet()
        .take(maxAuthors)
        .toList(growable: false);

enum WebOfTrustTier {
  self,
  directFollow,
  secondHop,
  muted,
  outside,
}

class WebOfTrustScore {
  const WebOfTrustScore({
    required this.tier,
    required this.score,
    required this.mutualFollows,
  });

  final WebOfTrustTier tier;
  final int score;
  final int mutualFollows;

  bool get isTrusted =>
      tier == WebOfTrustTier.self ||
      tier == WebOfTrustTier.directFollow ||
      tier == WebOfTrustTier.secondHop;

  /// Compact badge label for note/reply headers. Returns null when outside WoT
  /// so unknown accounts do not clutter dense feed rows.
  String? get compactLabel => switch (tier) {
        WebOfTrustTier.self => 'You · WoT 100',
        WebOfTrustTier.directFollow => 'WoT 100',
        WebOfTrustTier.secondHop =>
          mutualFollows > 1 ? 'WoT $score · $mutualFollows' : 'WoT $score',
        WebOfTrustTier.muted => 'Muted',
        WebOfTrustTier.outside => null,
      };

  /// Full label for user profile headers, always non-empty.
  String get profileLabel => switch (tier) {
        WebOfTrustTier.self => 'You · WoT 100',
        WebOfTrustTier.directFollow => mutualFollows > 0
            ? 'WoT 100 · Following ($mutualFollows mutual)'
            : 'WoT 100 · Following',
        WebOfTrustTier.secondHop => mutualFollows == 1
            ? 'WoT $score · Followed by 1 person you follow'
            : 'WoT $score · Followed by $mutualFollows people you follow',
        WebOfTrustTier.muted => 'WoT 0 · Muted',
        WebOfTrustTier.outside => 'WoT 0 · Outside your Web of Trust',
      };
}

int _secondHopScoreForMutuals(int mutualCount) {
  if (mutualCount <= 0) return 0;
  if (mutualCount == 1) return 40;
  if (mutualCount == 2) return 55;
  if (mutualCount == 3) return 65;
  if (mutualCount == 4) return 72;
  return math.min(92, 72 + (mutualCount - 4) * 4);
}

/// Hardened 2-hop Web of Trust graph anchored at [viewerPubkey].
///
/// Direct follows are verified from `kind: 3` replaceable events; second-hop
/// candidates are ranked by mutual-follow endorsements so a single noisy follow
/// cannot crowd out peers endorsed by multiple people you follow. Muted
/// accounts are excluded from both [directFollows] and [trustedAuthors].
class WebOfTrustSnapshot {
  const WebOfTrustSnapshot({
    required this.viewerPubkey,
    required this.directFollows,
    required this.trustedAuthors,
    required this.mutualCounts,
    this.mutedAuthors = const <String>{},
    this.updatedAtSeconds = 0,
  });

  static const _prefsPrefix = 'molstr.wot.v1.';

  final String viewerPubkey;
  final Set<String> directFollows;
  final Set<String> trustedAuthors;
  final Map<String, int> mutualCounts;
  final Set<String> mutedAuthors;
  final int updatedAtSeconds;

  int get secondHopCount {
    var count = 0;
    for (final pk in trustedAuthors) {
      if (pk != viewerPubkey && !directFollows.contains(pk)) count++;
    }
    return count;
  }

  WebOfTrustScore scoreFor(String pubkey) {
    final normalized = _normalizePubkey(pubkey);
    if (normalized == null) {
      return const WebOfTrustScore(
        tier: WebOfTrustTier.outside,
        score: 0,
        mutualFollows: 0,
      );
    }
    if (mutedAuthors.contains(normalized)) {
      return const WebOfTrustScore(
        tier: WebOfTrustTier.muted,
        score: 0,
        mutualFollows: 0,
      );
    }
    final mutuals = mutualCounts[normalized] ?? 0;
    if (normalized == viewerPubkey) {
      return WebOfTrustScore(
        tier: WebOfTrustTier.self,
        score: 100,
        mutualFollows: mutuals,
      );
    }
    if (directFollows.contains(normalized)) {
      return WebOfTrustScore(
        tier: WebOfTrustTier.directFollow,
        score: 100,
        mutualFollows: mutuals,
      );
    }
    if (trustedAuthors.contains(normalized) && mutuals > 0) {
      return WebOfTrustScore(
        tier: WebOfTrustTier.secondHop,
        score: _secondHopScoreForMutuals(mutuals),
        mutualFollows: mutuals,
      );
    }
    return const WebOfTrustScore(
      tier: WebOfTrustTier.outside,
      score: 0,
      mutualFollows: 0,
    );
  }

  /// Returns prioritized authors (`viewer` -> `directFollows` -> highest-mutual
  /// second-hop peers) for targeted relay `authors` queries when the user turns
  /// on `Web of Trust only`.
  List<String> prioritizedFeedAuthors({int maxAuthors = 100}) {
    if (maxAuthors <= 0) return const [];
    final ordered = <String>[];
    final seen = <String>{};

    void addKey(String pk) {
      if (ordered.length >= maxAuthors) return;
      if (!mutedAuthors.contains(pk) && seen.add(pk)) {
        ordered.add(pk);
      }
    }

    addKey(viewerPubkey);
    final sortedDirect = directFollows.toList()
      ..sort((a, b) {
        final byMutual = (mutualCounts[b] ?? 0).compareTo(mutualCounts[a] ?? 0);
        return byMutual != 0 ? byMutual : a.compareTo(b);
      });
    for (final pk in sortedDirect) {
      addKey(pk);
    }

    final secondHop = <String>[
      for (final pk in trustedAuthors)
        if (pk != viewerPubkey && !directFollows.contains(pk)) pk,
    ]..sort((a, b) {
        final byMutual = (mutualCounts[b] ?? 0).compareTo(mutualCounts[a] ?? 0);
        return byMutual != 0 ? byMutual : a.compareTo(b);
      });
    for (final pk in secondHop) {
      addKey(pk);
    }
    return ordered;
  }

  /// Returns a copy reflecting an immediate local follow/unfollow or mute change.
  WebOfTrustSnapshot withLocalOverrides({
    Set<String>? updatedFollows,
    Set<String>? updatedMutes,
  }) {
    final nextMutes = {
      for (final m in (updatedMutes ?? mutedAuthors))
        if (_normalizePubkey(m) case final pk?) pk,
    };
    final nextDirect = {
      for (final f in (updatedFollows ?? directFollows))
        if (_normalizePubkey(f) case final pk?
            when pk != viewerPubkey && !nextMutes.contains(pk))
          pk,
    };
    final nextTrusted = <String>{
      viewerPubkey,
      ...nextDirect,
      for (final pk in trustedAuthors)
        if (!nextMutes.contains(pk) &&
            (pk == viewerPubkey ||
                nextDirect.contains(pk) ||
                (mutualCounts[pk] ?? 0) > 0))
          pk,
    };
    return WebOfTrustSnapshot(
      viewerPubkey: viewerPubkey,
      directFollows: nextDirect,
      trustedAuthors: nextTrusted,
      mutualCounts: mutualCounts,
      mutedAuthors: nextMutes,
      updatedAtSeconds: updatedAtSeconds,
    );
  }

  Future<void> saveToPreferences(SharedPreferences preferences) async {
    final cappedMutuals = <String, int>{};
    final sortedMutualEntries = mutualCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final entry in sortedMutualEntries.take(2000)) {
      if (entry.value > 0) cappedMutuals[entry.key] = entry.value;
    }
    final payload = jsonEncode({
      'viewer': viewerPubkey,
      'direct': directFollows.take(2000).toList(),
      'trusted': trustedAuthors.take(2500).toList(),
      'mutuals': cappedMutuals,
      'muted': mutedAuthors.take(1000).toList(),
      'updatedAt': updatedAtSeconds,
    });
    await preferences.setString('$_prefsPrefix$viewerPubkey', payload);
  }

  static WebOfTrustSnapshot? loadFromPreferences(
    SharedPreferences preferences,
    String viewer,
  ) {
    final normalizedViewer = _normalizePubkey(viewer);
    if (normalizedViewer == null) return null;
    final raw = preferences.getString('$_prefsPrefix$normalizedViewer');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = safeJsonDecode(raw, maxLength: 524288);
      if (decoded is! Map<String, dynamic>) return null;
      if (_normalizePubkey(decoded['viewer'] as String?) != normalizedViewer) {
        return null;
      }
      Set<String> readSet(Object? list) {
        if (list is! List) return <String>{};
        return <String>{
          for (final item in list)
            if (item is String)
              if (_normalizePubkey(item) case final pk?) pk,
        };
      }

      final muted = <String>{
        ...readSet(decoded['muted']),
        for (final m in preferences
                .getStringList('molstr.lists.v1.10000.$normalizedViewer') ??
            const <String>[])
          if (_normalizePubkey(m) case final pk?) pk,
      };
      final direct = readSet(decoded['direct'])
        ..remove(normalizedViewer)
        ..removeAll(muted);
      final mutuals = <String, int>{};
      final rawMutuals = decoded['mutuals'];
      if (rawMutuals is Map) {
        rawMutuals.forEach((k, v) {
          final pk = k is String ? _normalizePubkey(k) : null;
          if (pk != null && v is int && v > 0 && !muted.contains(pk)) {
            mutuals[pk] = v;
          }
        });
      }
      final trusted = <String>{
        normalizedViewer,
        ...direct,
        ...readSet(decoded['trusted']),
      }..removeAll(muted);
      final updatedAt = decoded['updatedAt'] is int
          ? decoded['updatedAt'] as int
          : 0;
      return WebOfTrustSnapshot(
        viewerPubkey: normalizedViewer,
        directFollows: direct,
        trustedAuthors: trusted,
        mutualCounts: mutuals,
        mutedAuthors: muted,
        updatedAtSeconds: updatedAt,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Builds a Sybil-resistant [WebOfTrustSnapshot] from verified `kind: 3` events.
WebOfTrustSnapshot buildWebOfTrustSnapshot({
  required String viewer,
  required Iterable<String> follows,
  required Iterable<NostrEvent> verifiedLists,
  Iterable<String> mutedPubkeys = const <String>[],
  int maxSecondHop = 2000,
  int maxExpansionAuthors = 40,
  int updatedAtSeconds = 0,
}) {
  final normalizedViewer =
      _normalizePubkey(viewer) ?? viewer.trim().toLowerCase();
  final muted = <String>{
    for (final raw in mutedPubkeys)
      if (_normalizePubkey(raw) case final pk? when pk != normalizedViewer) pk,
  };
  final direct = <String>{
    for (final raw in follows)
      if (_normalizePubkey(raw) case final pk?
          when pk != normalizedViewer && !muted.contains(pk))
        pk,
  };

  final mutualCounts = <String, int>{};
  for (final author in _expansionAuthors(
    normalizedViewer,
    direct,
    maxAuthors: maxExpansionAuthors,
  )) {
    final keys = latestFollowKeys(verifiedLists, author) ?? const <String>[];
    final seenForEndorser = <String>{};
    for (final candidate in keys) {
      if (candidate == normalizedViewer ||
          muted.contains(candidate) ||
          !seenForEndorser.add(candidate)) {
        continue;
      }
      mutualCounts[candidate] = (mutualCounts[candidate] ?? 0) + 1;
    }
  }

  final secondHopCandidates = <String>[
    for (final entry in mutualCounts.entries)
      if (!direct.contains(entry.key) && entry.value > 0) entry.key,
  ]..sort((a, b) {
      final byCount =
          (mutualCounts[b] ?? 0).compareTo(mutualCounts[a] ?? 0);
      return byCount != 0 ? byCount : a.compareTo(b);
    });

  final trusted = <String>{
    normalizedViewer,
    ...direct,
    ...secondHopCandidates.take(maxSecondHop),
  };

  return WebOfTrustSnapshot(
    viewerPubkey: normalizedViewer,
    directFollows: direct,
    trustedAuthors: trusted,
    mutualCounts: mutualCounts,
    mutedAuthors: muted,
    updatedAtSeconds: updatedAtSeconds,
  );
}

Set<String> buildTrustSet({
  required String viewer,
  required List<String> follows,
  required Iterable<NostrEvent> verifiedLists,
}) {
  return buildWebOfTrustSnapshot(
    viewer: viewer,
    follows: follows,
    verifiedLists: verifiedLists,
    maxExpansionAuthors: 20,
  ).trustedAuthors;
}

/// Loads and verifies the user's 2-hop [WebOfTrustSnapshot] across [relays]
/// (plus directory fallback relays when [includeDirectoryRelays] is true) and
/// falls back to cached follow state in [preferences] if relays time out.
Future<WebOfTrustSnapshot?> loadWebOfTrustSnapshot({
  required RelayService relayService,
  required String viewer,
  required List<String> relays,
  SharedPreferences? preferences,
  bool includeDirectoryRelays = true,
}) async {
  final normalizedViewer = _normalizePubkey(viewer);
  if (normalizedViewer == null) return null;

  if (relays.isEmpty && !includeDirectoryRelays) return null;

  final globalRelays = includeDirectoryRelays
      ? (preferences != null
          ? UserRelayService.loadGlobalRelaysFrom(preferences)
          : UserRelayService.defaultGlobalRelays)
      : const <String>[];
  final primaryRelays = relays.isNotEmpty ? relays : globalRelays;
  if (primaryRelays.isEmpty) return null;

  List<String>? follows;
  var activeQueryRelays = primaryRelays;
  try {
    final ownList = await relayService.queryEvents(
      {
        'kinds': [3],
        'authors': [normalizedViewer],
        'limit': 5,
      },
      primaryRelays,
    );
    if (ownList.events.isNotEmpty) {
      follows = latestFollowKeys(ownList.events, normalizedViewer);
    } else if (!includeDirectoryRelays && ownList.reachedRelay) {
      follows = const <String>[];
    }
  } catch (_) {
    follows = null;
  }

  // If selected relays did not hold the viewer's kind-3 list (or returned an
  // empty EOSE because the contact list lives on purplepag.es / primal),
  // consult global directory relays when permitted.
  if ((follows == null || follows.isEmpty) && globalRelays.isNotEmpty) {
    final extraRelays =
        globalRelays.where((r) => !primaryRelays.contains(r)).toList();
    if (extraRelays.isNotEmpty) {
      activeQueryRelays = <String>{...primaryRelays, ...extraRelays}.toList();
      try {
        final fallbackList = await relayService.queryEvents(
          {
            'kinds': [3],
            'authors': [normalizedViewer],
            'limit': 5,
          },
          extraRelays,
        );
        if (fallbackList.events.isNotEmpty) {
          follows = latestFollowKeys(fallbackList.events, normalizedViewer);
        } else if (follows == null && fallbackList.reachedRelay) {
          follows = const <String>[];
        }
      } catch (_) {
        // Preserve any non-null empty result from primaryRelays if reachable.
      }
    }
  }

  // Fallback to locally cached follow list (e.g. Amber / offline / slow relay)
  // when relays did not return a kind-3 event.
  if ((follows == null || follows.isEmpty) && preferences != null) {
    final cached = <String>{
      ...?preferences.getStringList('molstr.follows.v2.$normalizedViewer'),
      ...?preferences.getStringList('molstr.follows.$normalizedViewer'),
      ...?preferences.getStringList('molstr.follows.v2.$viewer'),
    };
    if (cached.isNotEmpty) {
      follows = [
        for (final item in cached)
          if (_normalizePubkey(item) case final pk?) pk,
      ];
    } else if (follows == null) {
      final prev =
          WebOfTrustSnapshot.loadFromPreferences(preferences, normalizedViewer);
      if (prev != null) return prev;
    }
  }

  if (follows == null) return null;

  final muted = <String>{
    if (preferences != null)
      for (final m in preferences
              .getStringList('molstr.lists.v1.10000.$normalizedViewer') ??
          const <String>[])
        if (_normalizePubkey(m) case final pk?) pk,
  };

  final authors = _expansionAuthors(normalizedViewer, follows, maxAuthors: 40);
  var verifiedLists = const <NostrEvent>[];

  if (authors.isNotEmpty) {
    try {
      final query = await relayService.queryEvents(
        {
          'kinds': [3],
          'authors': authors,
          'limit': 80,
        },
        activeQueryRelays,
      );
      verifiedLists = query.events;
    } catch (_) {
      // Keep direct follows usable if second-hop lookup fails.
    }
  }

  final snapshot = buildWebOfTrustSnapshot(
    viewer: normalizedViewer,
    follows: follows,
    verifiedLists: verifiedLists,
    mutedPubkeys: muted,
    updatedAtSeconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
  );
  if (preferences != null) {
    await snapshot.saveToPreferences(preferences);
  }
  return snapshot;
}

Future<Set<String>?> loadTrustSet({
  required RelayService relayService,
  required String viewer,
  required List<String> relays,
  SharedPreferences? preferences,
  bool includeDirectoryRelays = false,
}) async {
  final snapshot = await loadWebOfTrustSnapshot(
    relayService: relayService,
    viewer: viewer,
    relays: relays,
    preferences: preferences,
    includeDirectoryRelays: includeDirectoryRelays,
  );
  return snapshot?.trustedAuthors;
}

List<NostrEvent> collapseRepeatedNotes(Iterable<NostrEvent> notes) {
  final newestFirst = notes.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final seen = <(String, String)>{};

  return [
    for (final note in newestFirst)
      if (seen.add((note.pubkey, note.content.trim()))) note,
  ];
}

/// Signals used by the local spam heuristics. Nothing here hides accounts
/// inside the user's Web of Trust, and every rule is opt-in.
class SpamSignals {
  const SpamSignals({
    required this.hasProfile,
    required this.isTrusted,
    required this.identicalCopiesObserved,
  });

  final bool hasProfile;
  final bool isTrusted;
  final int identicalCopiesObserved;
}

SpamSignals spamSignalsFor({
  required NostrEvent note,
  required FeedResult result,
  required Set<String>? trustedAuthors,
}) {
  final key = note.content.trim().toLowerCase();
  final authorLower = note.pubkey.toLowerCase();
  var copies = 0;
  for (final other in result.notes) {
    if (other.pubkey.toLowerCase() == authorLower &&
        other.content.trim().toLowerCase() == key) {
      copies++;
    }
  }
  return SpamSignals(
    hasProfile: result.profiles.containsKey(note.pubkey) ||
        result.profiles.containsKey(authorLower),
    isTrusted: trustedAuthors?.contains(authorLower) ?? false,
    identicalCopiesObserved: copies,
  );
}

/// Returns true when [note] should be hidden under the given rules.
/// Trusted authors are never hidden, whatever the signals say.
bool matchesSpamRules({
  required SpamSignals signals,
  required bool hideNoProfile,
  required bool hideLowSocial,
  required int minRepeats,
}) {
  if (signals.isTrusted) return false;
  if (hideNoProfile && !signals.hasProfile) return true;
  if (hideLowSocial && signals.identicalCopiesObserved >= minRepeats) {
    return true;
  }
  return false;
}
