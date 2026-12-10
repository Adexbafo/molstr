import '../nostr/nostr_event.dart';
import 'zap_observed_profiles.dart';

/// A bounded snapshot supplied by a future relay adapter. EOSE from all relays
/// means only that these subscriptions ended, not that the data is complete.
/// Receipt signatures and payment claims have NOT been checked here. This is
/// not connected to relay sockets, provider lookups, UI, or payments.
class ZapRelaySnapshot {
  ZapRelaySnapshot._(this.profiles, List<NostrEvent> receipts)
      : receipts = List.unmodifiable(receipts);
  final ObservedZapProfiles profiles;
  final List<NostrEvent> receipts;
}

/// Fail-closed collector for events already parsed by a bounded transport. The
/// adapter MUST apply a raw frame cap before parsing, enforce subscription and
/// filter membership, use the actual EOSE signal, and call fail() on CLOSED,
/// timeout, truncation, malformed/oversized frames, disconnect or any error.
/// Do not substitute the existing _queryRelayFilters completion semantics.
class ZapRelayCollection {
  ZapRelayCollection({
    required Set<String> relayIds,
    required Set<String> authors,
    required Set<String> targetIds,
    required this.routingGeneration,
  })  : _relayIds = Set.unmodifiable(relayIds),
        _authors = Set.unmodifiable(authors),
        _targets = Set.unmodifiable(targetIds),
        _generation = routingGeneration() {
    if (_relayIds.isEmpty ||
        _relayIds.length > 8 ||
        _relayIds.any((s) => s.isEmpty || s.length > 256) ||
        _authors.isEmpty ||
        _authors.length > 60 ||
        _targets.isEmpty ||
        _targets.length > 64 ||
        _authors.any((s) => !_hex.hasMatch(s)) ||
        _targets.any((s) => !_hex.hasMatch(s))) {
      throw ArgumentError('Invalid collection scope');
    }
  }
  static final _hex = RegExp(r'^[0-9a-f]{64}$');
  static const maxMessages = 1024;
  static const maxProfiles = 512;
  static const maxReceipts = 64;
  static const maxCharacters = 1000000;
  final Set<String> _relayIds;
  final Set<String> _authors;
  final Set<String> _targets;
  final int Function() routingGeneration;
  final int _generation;
  final _eose = <String>{};
  final _profiles = <NostrEvent>[];
  final _receipts = <NostrEvent>[];
  int _messages = 0;
  int _characters = 0;
  bool _failed = false;
  bool _sealed = false;

  /// Data after EOSE and unknown relay IDs are protocol errors, not ignored.
  void add(String relayId, NostrEvent event) {
    if (_sealed) throw StateError('Collection is sealed');
    if (_failed) return;
    if (!_relayIds.contains(relayId) ||
        _eose.contains(relayId) ||
        ++_messages > maxMessages) {
      _failed = true;
      return;
    }
    if (event.kind != 0 && event.kind != 9735) return;
    // Bound before inspecting tags or copying. A plausible oversized event is
    // not silently dropped since doing so might hide a newer profile/receipt.
    final snapshot = _copy(event);
    if (snapshot == null) {
      _failed = true;
      return;
    }
    if (event.kind == 0 && !_authors.contains(event.pubkey)) return;
    if (event.kind == 9735 &&
        !event.tags.any(
            (t) => t.length >= 2 && t[0] == 'e' && _targets.contains(t[1]))) {
      return;
    }
    _characters += snapshot.$2;
    if (_characters > maxCharacters) {
      _failed = true;
      return;
    }
    if (event.kind == 0) {
      if (_profiles.length >= maxProfiles) {
        _failed = true;
        return;
      }
      _profiles.add(snapshot.$1);
    } else {
      if (_receipts.length >= maxReceipts) {
        _failed = true;
        return;
      }
      _receipts.add(snapshot.$1);
    }
  }

  void endOfStoredEvents(String relayId) {
    if (_sealed) throw StateError('Collection is sealed');
    if (!_relayIds.contains(relayId) || !_eose.add(relayId)) _failed = true;
  }

  void fail() {
    _failed = true;
  }

  /// Returns null for partial, invalid, changed-routing or failed snapshots.
  /// Prior profiles/blocked authors must come from an independently maintained
  /// trusted selection and be retained by the caller across refreshes.
  Future<ZapRelaySnapshot?> finish({
    Iterable<NostrEvent> previousProfiles = const [],
    Set<String> previouslyBlocked = const {},
  }) async {
    if (_sealed) return null;
    _sealed = true;
    try {
      if (_failed ||
          _eose.length != _relayIds.length ||
          routingGeneration() != _generation) {
        return null;
      }
      final selected = await selectObservedZapProfiles(
          authors: _authors,
          observed: _profiles,
          previous: previousProfiles,
          previouslyBlocked: previouslyBlocked);
      if (_failed ||
          !selected.inputWithinLimits ||
          routingGeneration() != _generation) {
        return null;
      }
      return ZapRelaySnapshot._(selected, _receipts);
    } catch (_) {
      return null;
    }
  }
}

(NostrEvent, int)? _copy(NostrEvent event) {
  final contentLimit = event.kind == 0 ? 16384 : 4096;
  if (event.id.length != 64 ||
      event.pubkey.length != 64 ||
      event.sig.length != 128 ||
      event.content.length > contentLimit ||
      event.tags.length > 128) {
    return null;
  }
  var count = event.content.length + 256;
  var tagCount = 0;
  final tags = <List<String>>[];
  for (final tag in event.tags) {
    if (tag.length > 16) return null;
    final copied = <String>[];
    for (var i = 0; i < tag.length; i++) {
      final value = tag[i];
      var limit = 2048;
      if (event.kind == 9735 && i == 1 && tag.isNotEmpty) {
        if (tag[0] == 'description') limit = 16384;
        if (tag[0] == 'bolt11') limit = 4096;
      }
      tagCount += value.length;
      if (value.length > limit || tagCount > 32768) return null;
      copied.add(value);
    }
    tags.add(List.unmodifiable(copied));
  }
  count += tagCount;
  return (
    NostrEvent(
        id: event.id,
        pubkey: event.pubkey,
        createdAt: event.createdAt,
        kind: event.kind,
        tags: List.unmodifiable(tags),
        content: event.content,
        sig: event.sig),
    count
  );
}
