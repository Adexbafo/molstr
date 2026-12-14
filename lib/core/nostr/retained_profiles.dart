import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'nostr_event.dart';

/// Display-only last verified kind-0 snapshots, not provider/payment authority.
/// Public profile data may outlive an account removal; clear app data to erase.
class RetainedProfiles {
  RetainedProfiles(this.preferences);
  final SharedPreferences? preferences;
  static const storageKey = 'nostr.verified_display_profiles.v1';
  static const maxProfiles = 64;
  final Map<String, NostrEvent> _events = {};
  bool _loaded = false;

  void _load() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = preferences?.getString(storageKey);
      if (raw == null || raw.length > 1048576) return;
      final json = jsonDecode(raw);
      if (json is! List || json.length > maxProfiles) return;
      for (final item in json) {
        if (item is! Map<String, dynamic>) continue;
        final event = NostrEvent.fromJsonVerified(item);
        if (event != null) _retain(event);
      }
    } catch (_) {/* Corrupt display cache is ignored, never trusted. */}
  }

  void _retain(NostrEvent event) {
    if (event.kind != 0 ||
        event.content.length > 8192 ||
        ProfileMetadata.fromKind0(event) == null) {
      return;
    }
    final previous = _events[event.pubkey];
    if (previous != null && !isPreferredReplaceableEvent(event, previous)) {
      return;
    }
    _events.remove(event.pubkey);
    _events[event.pubkey] = event;
    while (_events.length > maxProfiles) {
      _events.remove(_events.keys.first);
    }
  }

  Map<String, ProfileMetadata> read(Iterable<String> authors) {
    _load();
    return {
      for (final author in authors)
        if (_events[author] case final event?)
          author: ProfileMetadata.fromKind0(event)!,
    };
  }

  /// Rechecks signatures even if a relay caller already verified the input.
  Future<void> retain(Iterable<NostrEvent> events) async {
    _load();
    for (final event in events) {
      if (event.kind != 0 || event.content.length > 8192) continue;
      final checked = NostrEvent.fromJsonVerified(event.toJson());
      if (checked != null) _retain(checked);
    }
    try {
      await preferences?.setString(storageKey,
          jsonEncode(_events.values.map((event) => event.toJson()).toList()));
    } catch (_) {/* A failed optional cache write cannot fail a relay query. */}
  }
}
