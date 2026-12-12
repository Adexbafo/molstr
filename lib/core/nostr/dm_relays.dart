import 'nostr_event.dart';
import 'relay_url_policy.dart';

/// NIP-17 DM relay list. Replaceable, so relays keep only the newest.
const int kDmRelayListKind = 10050;

/// Extracts canonical public `wss://` relay URLs from a kind 10050 event.
///
/// Malformed, non-wss, loopback, IP-literal, internal-domain, credentialed,
/// fragmented, and empty entries are dropped. `.onion` relays are accepted
/// only when [allowOnion] is true.
List<String> parseDmRelayList(
  NostrEvent event, {
  bool allowOnion = false,
}) {
  if (event.kind != kDmRelayListKind) return const [];

  final relays = <String>[];
  final seen = <String>{};

  for (final tag in event.tags) {
    if (tag.length < 2 || tag[0] != 'relay') continue;

    final normalized = tryNormalizeRemoteRelayUrl(
      tag[1],
      allowOnion: allowOnion,
    );
    if (normalized == null) continue;

    if (seen.add(normalized)) relays.add(normalized);
  }

  return relays;
}

/// Selects the newest verified kind 10050 event authored strictly by
/// [expectedAuthorPubkey] using deterministic NIP-01 `(created_at, id)`
/// tie-breaking, then parses its safe `wss://` relay URLs.
List<String> pickLatestDmRelayList(
  Iterable<NostrEvent> events, {
  required String expectedAuthorPubkey,
  bool allowOnion = false,
}) {
  final expectedLower = expectedAuthorPubkey.trim().toLowerCase();
  if (expectedLower.isEmpty) return const [];

  NostrEvent? latest;
  for (final event in events) {
    if (event.kind != kDmRelayListKind) continue;
    if (event.pubkey.toLowerCase() != expectedLower) continue;
    if (latest == null || isPreferredReplaceableEvent(event, latest)) {
      latest = event;
    }
  }
  if (latest == null) return const [];
  return parseDmRelayList(latest, allowOnion: allowOnion);
}
