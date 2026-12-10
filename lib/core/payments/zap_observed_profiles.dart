import 'package:flutter/foundation.dart';

import '../nostr/nostr_event.dart';

/// A bounded snapshot of signed kind-0 events observed on supplied relays.
/// This does not prove that any relay returned the globally newest profile.
/// It is not currently wired into provider requests or visible zap counts.
class ObservedZapProfiles {
  ObservedZapProfiles._(Map<String, NostrEvent> profiles, Set<String> blocked,
      this.inputWithinLimits)
      : profiles = Map.unmodifiable(profiles),
        blockedAuthors = Set.unmodifiable(blocked);

  /// Latest verified event per requested author, including profiles without a
  /// Lightning address. Choosing an older profile as fallback is unsafe.
  final Map<String, NostrEvent> profiles;

  /// Authors whose input was too large to examine safely. Do not fall back to
  /// an older profile for them, even if a forged oversized event caused this.
  final Set<String> blockedAuthors;

  /// False means the entire snapshot must be treated as unavailable.
  final bool inputWithinLimits;
}

typedef _ProfileSelectionInput = ({
  List<NostrEvent> events,
  Set<String> authors,
  Set<String> blocked,
});

/// Verify and select profiles off the UI isolate. Re-supply the last verified
/// snapshots as [previous] so a later partial relay response cannot roll back
/// a newer observed event. No relay or provider requests are made here.
///
/// A future integration must retain previous snapshots and blocked state,
/// refresh them with appropriate TTL/invalidation, check routing generation,
/// and discard results after context changes. A successful selection alone is
/// not a proof of freshness or authority to show a zap badge.
Future<ObservedZapProfiles> selectObservedZapProfiles({
  required Set<String> authors,
  required Iterable<NostrEvent> observed,
  Iterable<NostrEvent> previous = const [],
  Set<String> previouslyBlocked = const {},
}) async {
  final keyPattern = RegExp(r'^[0-9a-f]{64}$');
  if (authors.length > 60 ||
      authors.any((key) => !keyPattern.hasMatch(key)) ||
      !authors.containsAll(previouslyBlocked)) {
    return ObservedZapProfiles._({}, {}, false);
  }

  final snapshots = <NostrEvent>[];
  final blocked = Set<String>.of(previouslyBlocked);
  var count = 0;
  for (final event in [...previous.take(513), ...observed.take(513)]) {
    if (++count > 512) return ObservedZapProfiles._({}, authors, false);
    if (event.kind != 0 || !authors.contains(event.pubkey)) continue;
    // Malformed id/signature lengths cannot be verified. Oversized otherwise
    // plausible inputs block the author rather than selecting an older key.
    if (!keyPattern.hasMatch(event.id) ||
        !RegExp(r'^[0-9a-f]{128}$').hasMatch(event.sig)) {
      continue;
    }
    if (!_bounded(event)) {
      blocked.add(event.pubkey);
      continue;
    }
    snapshots.add(NostrEvent(
      id: event.id,
      pubkey: event.pubkey,
      createdAt: event.createdAt,
      kind: event.kind,
      content: event.content,
      sig: event.sig,
      tags: [for (final tag in event.tags) List<String>.of(tag)],
    ));
  }
  final input =
      (events: snapshots, authors: Set<String>.of(authors), blocked: blocked);
  try {
    final result = await compute(_selectProfiles, input);
    return ObservedZapProfiles._(result, blocked, true);
  } catch (_) {
    // A failed worker must never turn an unknown profile into an older one.
    return ObservedZapProfiles._({}, authors, false);
  }
}

bool _bounded(NostrEvent event) {
  if (event.content.length > 16384 || event.tags.length > 128) return false;
  var length = 0;
  for (final tag in event.tags) {
    if (tag.length > 16) return false;
    for (final item in tag) {
      if (item.length > 2048) return false;
      length += item.length;
      if (length > 32768) return false;
    }
  }
  return true;
}

Map<String, NostrEvent> _selectProfiles(_ProfileSelectionInput input) {
  final latest = <String, NostrEvent>{};
  for (final event in input.events) {
    if (!input.authors.contains(event.pubkey) ||
        input.blocked.contains(event.pubkey)) {
      continue;
    }
    final verified = NostrEvent.fromJsonVerified(event.toJson());
    if (verified == null) continue;
    final old = latest[verified.pubkey];
    if (old == null ||
        verified.createdAt > old.createdAt ||
        (verified.createdAt == old.createdAt &&
            verified.id.compareTo(old.id) < 0)) {
      latest[verified.pubkey] = NostrEvent(
        id: verified.id,
        pubkey: verified.pubkey,
        createdAt: verified.createdAt,
        kind: verified.kind,
        content: verified.content,
        sig: verified.sig,
        tags: List.unmodifiable(
            verified.tags.map((tag) => List<String>.unmodifiable(tag))),
      );
    }
  }
  return latest;
}
