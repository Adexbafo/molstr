import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../network/tor_proxy_service.dart';
import '../payments/zap_receipt.dart';
import 'nostr_event.dart';
import 'note_engagement.dart';
import 'poll_results.dart';
import 'ingress_limits.dart';
import '../log.dart';
import 'relay_url_policy.dart';
import 'safe_json.dart';
import 'retained_profiles.dart';
import 'accepted_reply_observations.dart';
import 'engagement_observations.dart';

class FeedResult {
  const FeedResult({
    required this.notes,
    required this.profiles,
    required this.noteRelays,
    required this.connectedRelays,
    required this.failedRelays,
    this.polls = const [],
    this.articles = const [],
  });

  final List<NostrEvent> notes;
  final List<NostrEvent> polls;
  final List<NostrEvent> articles;
  final Map<String, ProfileMetadata> profiles;
  final Map<String, Set<String>> noteRelays;
  final List<String> connectedRelays;
  final List<String> failedRelays;
}

class _RawEvent {
  const _RawEvent(this.json, this.relay);
  final Map<String, dynamic> json;
  final String relay;
}

class _VerifiedEvent {
  const _VerifiedEvent(this.event, this.relay);
  final NostrEvent event;
  final String relay;
}

/// Trending is a small, untrusted sample, not an exhaustive feed. Interleave
/// relays before spending at most 48 signature checks, including invalid copies.
List<_VerifiedEvent> _verifyTrendingSample(List<_RawEvent> raw) {
  final groups = <String, List<_RawEvent>>{};
  for (final event in raw) {
    groups.putIfAbsent(event.relay, () => []).add(event);
  }
  final selected = <_RawEvent>[];
  final copies = <String>{};
  for (var index = 0; selected.length < 48; index++) {
    var found = false;
    for (final group in groups.values) {
      if (index >= group.length) continue;
      found = true;
      final item = group[index];
      final json = item.json;
      final key = jsonEncode([
        json['id'],
        json['pubkey'],
        json['created_at'],
        json['kind'],
        json['tags'],
        json['content'],
        json['sig']
      ]);
      if (copies.add(key)) selected.add(item);
      if (selected.length == 48) break;
    }
    if (!found) break;
  }
  return _verifyRawEvents(selected);
}

/// Runs in a background isolate so slow pure-Dart verification
/// never blocks the UI thread.
List<_VerifiedEvent> _verifyRawEvents(List<_RawEvent> rawEvents) {
  final result = <_VerifiedEvent>[];

  // The same signed event is often delivered by every relay. Cache only an
  // exact copy of all signed fields and the signature, never by ID alone:
  // a forged event claiming a real ID must not inherit verification.
  final verifiedCopies = <String, NostrEvent>{};
  for (final raw in rawEvents) {
    final json = raw.json;
    final key = jsonEncode([
      json['id'],
      json['pubkey'],
      json['created_at'],
      json['kind'],
      json['tags'],
      json['content'],
      json['sig']
    ]);
    var event = verifiedCopies[key];
    if (event == null) {
      event = NostrEvent.fromJsonVerified(json);
      if (event == null) continue;
      verifiedCopies[key] = event;
    }
    result.add(_VerifiedEvent(event, raw.relay));
  }

  return result;
}

typedef _TallyInput = ({
  List<String> ids,
  List<NostrEvent> events,
  Map<String, String> names,
  Map<String, ProfileMetadata> profiles,
});

Map<String, NoteEngagement> _tallyOnWorker(_TallyInput input) =>
    tallyNoteEngagement(
        noteIds: input.ids,
        verifiedEvents: input.events,
        senderNames: input.names,
        senderProfiles: input.profiles);

List<String> _zapSendersOnWorker(List<NostrEvent> events) => {
      for (final event in events)
        if (event.kind == 9735) validateZapReceipt(event)?.senderPubkey,
    }.whereType<String>().toList();

class RelayQueryResult {
  const RelayQueryResult({
    required this.events,
    required this.respondingRelays,
  });

  final List<NostrEvent> events;
  final int respondingRelays;

  bool get reachedRelay => respondingRelays > 0;
}

class RelayService {
  RelayService({SharedPreferences? preferences})
      : _preferences = preferences,
        _retainedProfiles = RetainedProfiles(preferences);

  final RetainedProfiles _retainedProfiles;

  /// Shared display-only observations survive navigation and card recycling.
  final acceptedReplies = AcceptedReplyObservations();
  final engagementObservations = EngagementObservations();
  Map<String, ProfileMetadata> retainedDisplayProfiles(
          Iterable<String> authors) =>
      _retainedProfiles.read(authors);

  /// Display-only fallback; never use for Lightning provider authorization.
  Future<Map<String, ProfileMetadata>> fetchDisplayProfiles(
          List<String> relays, List<String> authors) =>
      _fetchProfiles(relays, authors);

  static const _relaysKey = 'nostr.relays';

  static const defaultRelays = <String>[
    'wss://relay.damus.io',
    'wss://nos.lol',
    'wss://relay.primal.net',
    'wss://relay.nostr.net',
    'wss://relay.snort.social',
  ];

  final SharedPreferences? _preferences;

  List<String> loadRelays() {
    final stored = _preferences?.getStringList(_relaysKey);
    if (stored == null) {
      return List<String>.from(defaultRelays);
    }
    final cleaned = <String>[];
    final seen = <String>{};
    for (final raw in stored) {
      final normalized = tryNormalizeConfiguredRelayUrl(raw);
      if (normalized != null && seen.add(normalized)) {
        cleaned.add(normalized);
      }
    }
    return cleaned;
  }

  Future<void> saveRelays(List<String> relays) async {
    final prefs = _preferences;
    if (prefs == null) {
      throw StateError('Preferences unavailable');
    }
    final cleaned = <String>[];
    final seen = <String>{};
    for (final raw in relays) {
      final normalized = normalizeRelayUrl(raw);
      if (seen.add(normalized)) {
        cleaned.add(normalized);
      }
    }
    final saved = await prefs.setStringList(_relaysKey, cleaned);
    if (!saved) {
      throw StateError('Could not save relay list');
    }
  }

  /// Publishes [event] to [relays] and returns relay -> status.
  /// 'ok' means the relay accepted it (NIP-01 ["OK", id, true, msg]).
  Future<Map<String, String>> publishEvent(
    NostrEvent event,
    List<String> relays, {
    Duration timeout = const Duration(seconds: 5),
    void Function(String relay, String status)? onRelayResult,
  }) async {
    final results = <String, String>{};
    // Default 5s timeout is too tight for cold Orbot SOCKS5 circuit build +
    // exit DNS + TLS + NIP-01 OK after returning from an external signer
    // such as Amber. Scale default publishes to 12s over Tor (8s direct),
    // while honoring explicit custom caller/test timeouts unchanged.
    final effectiveTimeout = timeout == const Duration(seconds: 5)
        ? (TorProxyService.isTorRoutingActive
            ? const Duration(seconds: 12)
            : const Duration(seconds: 8))
        : timeout;
    final allowTransientRetry = timeout >= const Duration(seconds: 2);

    await Future.wait(relays.map((relayUrl) async {
      final torService = TorProxyService.activeInstalledService;
      final initialGen = torService?.routingGeneration;
      final targetUrl = tryNormalizeConnectableRelayUrl(
        relayUrl,
        torEnabled: TorProxyService.isTorRoutingActive,
      );
      if (targetUrl == null) {
        results[relayUrl] = 'failed';
        if (onRelayResult != null) {
          try {
            onRelayResult(relayUrl, 'failed');
          } catch (_) {/* Observer cannot interrupt delivery. */}
        }
        return;
      }

      var status = await _publishOnceToRelay(
        event: event,
        relayUrl: relayUrl,
        targetUrl: targetUrl,
        timeout: effectiveTimeout,
      );
      final isTransient = status == 'failed' ||
          status == 'timeout' ||
          status == 'connection closed';
      final routingUnchanged =
          torService == null || torService.routingGeneration == initialGen;
      if (isTransient && allowTransientRetry && routingUnchanged) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (torService == null || torService.routingGeneration == initialGen) {
          status = await _publishOnceToRelay(
            event: event,
            relayUrl: relayUrl,
            targetUrl: targetUrl,
            timeout: effectiveTimeout,
          );
        }
      }

      results[relayUrl] = status;
      if (onRelayResult != null) {
        try {
          onRelayResult(relayUrl, status);
        } catch (_) {/* Observer cannot interrupt delivery. */}
      }
    }));

    return results;
  }

  Future<String> _publishOnceToRelay({
    required NostrEvent event,
    required String relayUrl,
    required String targetUrl,
    required Duration timeout,
  }) async {
    RoutedWebSocket? routed;
    StreamSubscription<dynamic>? subscription;
    final torService = TorProxyService.activeInstalledService;
    final initialGen = torService?.routingGeneration;
    VoidCallback? routingListener;

    try {
      final done = Completer<String>();
      if (torService != null) {
        routingListener = () {
          if (torService.routingGeneration != initialGen) {
            routed?.abort();
            if (!done.isCompleted) done.complete('failed');
          }
        };
        torService.addRoutingListener(routingListener);
      }

      routed = TorProxyService.connectInstalledCancellableWebSocket(
        Uri.parse(targetUrl),
      );
      if (torService != null && torService.routingGeneration != initialGen) {
        routed.abort();
        return 'failed';
      }

      final ready = routed.channel.ready;
      ready.ignore();
      await ready.timeout(timeout);
      if (torService != null && torService.routingGeneration != initialGen) {
        routed.abort();
        return 'failed';
      }

      subscription = routed.channel.stream.listen(
        (raw) {
          if (raw is! String || done.isCompleted) return;
          if (!IngressLimits.acceptMessage(raw)) return;
          try {
            final message = safeJsonDecode(raw);
            if (message is List &&
                message.length >= 3 &&
                message[0] == 'OK' &&
                message[1] == event.id) {
              final accepted = message[2] == true;
              final reason = message.length > 3 && message[3] is String
                  ? message[3] as String
                  : '';
              done.complete(
                accepted
                    ? 'ok'
                    : (reason.isEmpty ? 'rejected' : 'rejected: $reason'),
              );
            }
          } catch (_) {}
        },
        onError: (_) {
          if (!done.isCompleted) done.complete('failed');
        },
        onDone: () {
          if (!done.isCompleted) done.complete('connection closed');
        },
      );

      routed.channel.sink.add(jsonEncode(['EVENT', event.toJson()]));

      final outcome =
          await done.future.timeout(timeout, onTimeout: () => 'timeout');
      final status =
          (torService != null && torService.routingGeneration != initialGen)
              ? 'failed'
              : outcome;
      debugLog('MolStr: publish -> $relayUrl: $status');
      return status;
    } catch (error) {
      debugLog('MolStr: publish failed on $relayUrl: $error');
      return 'failed';
    } finally {
      if (torService != null && routingListener != null) {
        torService.removeRoutingListener(routingListener);
      }
      unawaited(subscription?.cancel());
      routed?.abort();
    }
  }

  static String normalizeRelayUrl(String input) =>
      normalizeConfiguredRelayUrl(input);

  static final RegExp _singleHexIdPattern = RegExp(r'^[0-9a-f]{64}$');

  static String? _extractSingleLookupId(List<Map<String, dynamic>> filters) {
    if (filters.length != 1) return null;
    final filter = filters.first;
    if (!filter.keys.every((k) => k == 'ids' || k == 'limit')) return null;
    final ids = filter['ids'];
    if (ids is! List || ids.length != 1) return null;
    final id = ids.first;
    if (id is! String) return null;
    final normalized = id.trim().toLowerCase();
    return _singleHexIdPattern.hasMatch(normalized) ? normalized : null;
  }

  Future<
      ({
        List<_RawEvent> raw,
        List<String> connected,
        List<String> failed,
      })> _fanOutRelayFilters(
    List<String> relays,
    List<Map<String, dynamic>> filters, {
    required Duration relayTimeout,
    required Duration hardTimeout,
    Duration stragglerGrace = const Duration(milliseconds: 1500),
    int maxEventsPerRelay = IngressLimits.maxQueryLimit,
  }) async {
    final connected = <String>[];
    final failed = <String>[];
    final raw = <_RawEvent>[];
    if (relays.isEmpty || filters.isEmpty) {
      return (raw: raw, connected: connected, failed: failed);
    }

    if (TorProxyService.isTorRoutingActive) {
      if (relayTimeout < const Duration(seconds: 12)) {
        relayTimeout = const Duration(seconds: 12);
      }
      if (hardTimeout < const Duration(seconds: 26)) {
        hardTimeout = const Duration(seconds: 26);
      }
      stragglerGrace = const Duration(seconds: 4);
    }
    final singleLookupId = _extractSingleLookupId(filters);
    final cancelStragglers = Completer<void>();
    Timer? graceTimer;
    final quorum = (relays.length ~/ 2) + 1;

    try {
      await Future.wait(relays.map((relayUrl) async {
        try {
          final events = await _queryRelayFilters(
            relayUrl,
            filters,
            timeout: relayTimeout,
            cancelSignal: cancelStragglers.future,
            maxEvents: maxEventsPerRelay,
          ).timeout(hardTimeout);

          connected.add(relayUrl);
          raw.addAll(events.map((e) => _RawEvent(e, relayUrl)));

          if (singleLookupId != null && !cancelStragglers.isCompleted) {
            final foundVerified = events.any((e) {
              final verified = NostrEvent.fromJsonVerified(e);
              return verified != null && verified.id == singleLookupId;
            });
            if (foundVerified) {
              cancelStragglers.complete();
            }
          } else if (relays.length >= 2 &&
              graceTimer == null &&
              !cancelStragglers.isCompleted &&
              connected.length >= quorum &&
              raw.isNotEmpty) {
            graceTimer = Timer(stragglerGrace, () {
              if (!cancelStragglers.isCompleted) {
                cancelStragglers.complete();
              }
            });
          }
        } catch (error) {
          failed.add(relayUrl);
          debugLog('MolStr: $relayUrl failed: $error');
        }
      }));
    } finally {
      graceTimer?.cancel();
    }

    return (raw: raw, connected: connected, failed: failed);
  }

  Future<FeedResult> fetchFeed(
    List<String> relays, {
    int limit = 20,
    void Function(String status)? onStatus,
    List<String>? authors,
  }) async {
    onStatus?.call('Connecting to ${relays.length} relay(s)...');

    final filter = <String, dynamic>{
      'kinds': [1, 1068, 30023],
      'limit': limit,
    };
    if (authors != null) {
      filter['authors'] = authors;
    }

    final fanOut = await _fanOutRelayFilters(
      relays,
      [filter],
      relayTimeout: const Duration(seconds: 4),
      // _queryRelayFilters budgets connection readiness and collection
      // separately (4s each). A 6s outer deadline discarded healthy cold
      // connections and their received events before collection completed.
      // Cover both bounded phases plus scheduling/cleanup, without retrying.
      // The fan-out still applies quorum cancellation and Tor's own budgets.
      hardTimeout: const Duration(seconds: 9),
    );
    final connectedRelays = fanOut.connected;
    final failedRelays = fanOut.failed;
    final rawNotes = fanOut.raw;

    onStatus?.call('Verifying ${rawNotes.length} notes...');
    final verifiedNotes = await compute(_verifyRawEvents, rawNotes);

    final notesById = <String, NostrEvent>{};
    final pollsById = <String, NostrEvent>{};
    final articlesByKey = <String, NostrEvent>{};
    final noteRelays = <String, Set<String>>{};
    final allowedAuthors =
        authors?.map((author) => author.toLowerCase()).toSet();

    for (final item in verifiedNotes) {
      final event = item.event;
      if (allowedAuthors != null &&
          !allowedAuthors.contains(event.pubkey.toLowerCase())) {
        continue;
      }
      noteRelays.putIfAbsent(event.id, () => <String>{}).add(item.relay);

      switch (event.kind) {
        case 1:
          notesById.putIfAbsent(event.id, () => event);
        case 1068:
          pollsById.putIfAbsent(event.id, () => event);
        case 30023:
          // Parametrized replaceable: dedupe by author + d tag using NIP-01
          // deterministic (created_at, id) tie-breaking.
          final key = '${event.pubkey}|${event.dTag}';
          final existing = articlesByKey[key];
          if (existing == null ||
              isPreferredReplaceableEvent(event, existing)) {
            articlesByKey[key] = event;
          }
      }
    }

    final notes = notesById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final polls = pollsById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final articles = articlesByKey.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    debugLog(
      'MolStr: ${notes.length} notes, ${polls.length} polls, '
      '${articles.length} articles from ${rawNotes.length} raw',
    );

    // Authors are computed AFTER notes exist, then used for the kind-0 query.
    final profileAuthors = authors != null
        ? authors.toSet().toList()
        : <String>{
            ...notes.map((n) => n.pubkey),
            ...polls.map((p) => p.pubkey),
            ...articles.map((a) => a.pubkey),
          }.take(50).toList();

    onStatus?.call('Loading ${profileAuthors.length} author profiles...');
    final profiles = await _fetchProfiles(connectedRelays, profileAuthors);

    return FeedResult(
      notes: notes,
      polls: polls,
      articles: articles,
      profiles: profiles,
      noteRelays: noteRelays,
      connectedRelays: connectedRelays,
      failedRelays: failedRelays,
    );
  }

  /// Fetches the newest verified kind-0 profile for each author.
  Future<Map<String, ProfileMetadata>> _fetchProfiles(
    List<String> relays,
    List<String> authors,
  ) async {
    final profiles = _retainedProfiles.read(authors);
    if (relays.isEmpty || authors.isEmpty) return profiles;

    RelayQueryResult query;
    try {
      query = await queryEvents({
        'kinds': [0],
        'authors': authors
      }, relays);
    } catch (_) {
      return profiles;
    }
    final requestedAuthors =
        authors.map((author) => author.toLowerCase()).toSet();
    final latestEvents = <String, NostrEvent>{};
    for (final event in query.events) {
      final pubkeyLower = event.pubkey.toLowerCase();
      if (!requestedAuthors.contains(pubkeyLower)) continue;
      final profile = ProfileMetadata.fromKind0(event);
      if (profile == null) continue;
      final existingEvent = latestEvents[profile.pubkey];
      if (existingEvent == null ||
          isPreferredReplaceableEvent(event, existingEvent)) {
        latestEvents[profile.pubkey] = event;
        profiles[profile.pubkey] = profile;
      }
    }

    await _retainedProfiles.retain(latestEvents.values);
    profiles.addAll(_retainedProfiles.read(authors));

    debugLog(
      'MolStr: ${profiles.length} verified profiles from '
      '${query.events.length} events for ${authors.length} authors',
    );
    return _retainedProfiles.read(authors);
  }

  /// Fetches kind-1 replies that reference [eventId], oldest first.
  Future<FeedResult> fetchThread(String eventId, List<String> relays) async {
    final connected = <String>[];
    final failed = <String>[];
    final raw = <_RawEvent>[];

    await Future.wait(relays.map((relayUrl) async {
      try {
        final events = await _queryRelay(
          relayUrl,
          {
            'kinds': [1],
            '#e': [eventId],
            'limit': 100,
          },
          timeout: TorProxyService.isTorRoutingActive
              ? const Duration(seconds: 12)
              : const Duration(seconds: 4),
        ).timeout(TorProxyService.isTorRoutingActive
            ? const Duration(seconds: 26)
            : const Duration(seconds: 8));
        connected.add(relayUrl);
        raw.addAll(events.map((e) => _RawEvent(e, relayUrl)));
      } catch (error) {
        failed.add(relayUrl);
        debugLog('MolStr: thread query on $relayUrl failed: $error');
      }
    }));

    final verified = await compute(_verifyRawEvents, raw);
    final byId = <String, NostrEvent>{};
    final noteRelays = <String, Set<String>>{};
    final targetIdLower = eventId.toLowerCase();
    for (final item in verified) {
      final event = item.event;
      if (event.kind != 1) continue;
      final referencesTarget = event.tags.any(
        (tag) =>
            tag.length >= 2 &&
            tag[0] == 'e' &&
            tag[1].toLowerCase() == targetIdLower,
      );
      if (!referencesTarget) continue;
      byId.putIfAbsent(event.id, () => event);
      noteRelays.putIfAbsent(event.id, () => <String>{}).add(item.relay);
    }

    final replies = byId.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    final profiles = await _fetchProfiles(
      connected,
      replies.map((e) => e.pubkey).toSet().take(50).toList(),
    );

    debugLog('MolStr: thread $eventId has ${replies.length} replies');

    return FeedResult(
      notes: replies,
      profiles: profiles,
      noteRelays: noteRelays,
      connectedRelays: connected,
      failedRelays: failed,
    );
  }

  Future<Map<String, NoteEngagement>> fetchNoteEngagement(
    Iterable<String> noteIds,
    List<String> relays, {
    void Function(Map<String, NoteEngagement> counts)? onPartial,
  }) async {
    final ids = noteIds.toSet().take(60).toList();
    if (ids.isEmpty || relays.isEmpty) return const {};

    final fanOut = await _fanOutRelayFilters(
      relays,
      [
        {
          'kinds': [1, 6, 7, 16, 9735],
          '#e': ids,
          'limit': 300,
        },
        {
          'kinds': [1],
          '#q': ids,
          'limit': 150,
        },
      ],
      relayTimeout: const Duration(seconds: 4),
      hardTimeout: const Duration(seconds: 6),
    );
    final raw = fanOut.raw;
    final responding = fanOut.connected;

    if (responding.isEmpty) return const {};

    final verified = await compute(_verifyRawEvents, raw);

    final events = verified.map((item) => item.event).toList();
    final senderNames = <String, String>{};
    final senderProfiles = <String, ProfileMetadata>{};
    final input = (
      ids: ids,
      events: events,
      names: senderNames,
      profiles: senderProfiles
    );
    // Surface signed, verified receipt attribution before waiting for optional
    // author metadata. Fallback npubs require no extra network access.
    if (onPartial != null) {
      final partial = await compute(_tallyOnWorker, input);
      try {
        onPartial(partial);
      } catch (_) {/* Observer cannot affect the query. */}
    }
    final senders = await compute(_zapSendersOnWorker, events);
    if (senders.isNotEmpty) {
      senderProfiles
          .addAll(await _fetchProfiles(responding, senders.take(60).toList()));
      senderProfiles.forEach((pubkey, profile) {
        senderNames[pubkey] = profile.bestName;
      });
    }
    final counts = await compute(_tallyOnWorker, input);

    debugLog(
      'MolStr: counted ${verified.length} verified interaction deliveries '
      'for ${ids.length} notes',
    );

    return counts;
  }

  /// Fetches verified replies, likes, reposts, quotes, and author profiles
  /// for a single note [eventId].
  Future<NoteInteractions> fetchNoteInteractions(
    String eventId,
    List<String> relays,
  ) async {
    final fanOut = await _fanOutRelayFilters(
      relays,
      [
        {
          'kinds': [1, 6, 7, 16, 9735],
          '#e': [eventId],
          'limit': 200,
        },
        {
          'kinds': [1],
          '#q': [eventId],
          'limit': 100,
        },
      ],
      relayTimeout: const Duration(seconds: 5),
      hardTimeout: const Duration(seconds: 7),
    );
    final connected = fanOut.connected;
    final failed = fanOut.failed;
    final raw = fanOut.raw;

    final verified = await compute(_verifyRawEvents, raw);
    final eventRelays = <String, Set<String>>{};
    // A receipt is authored by a zap service, not necessarily the sender.
    // Resolve the sender from the validated embedded request first.
    final pubkeys = <String>{};
    for (final item in verified) {
      if (item.event.kind != 9735) continue;
      final zap = validateZapReceipt(item.event);
      if (zap != null) pubkeys.add(zap.senderPubkey);
    }

    for (final item in verified) {
      eventRelays.putIfAbsent(item.event.id, () => <String>{}).add(item.relay);
      pubkeys.add(item.event.pubkey);
    }

    final profiles = await _fetchProfiles(
      connected,
      pubkeys.take(60).toList(),
    );

    final result = buildNoteInteractions(
      targetId: eventId,
      verifiedEvents: verified.map((item) => item.event),
      profiles: profiles,
      eventRelays: eventRelays,
      connectedRelays: connected,
      failedRelays: failed,
    );

    debugLog(
      'MolStr: note $eventId interactions -> '
      '${result.replies.length} replies, ${result.likes.length} likes, '
      '${result.reposts.length} reposts, ${result.quotes.length} quotes',
    );

    return result;
  }

  /// Bounded verified observations for Discover. Kept separate from generic
  /// queries so Home, lookups, lists and payment verification are unaffected.
  Future<RelayQueryResult> queryTrendingEvents(List<String> relays) async {
    final watch = Stopwatch()..start();
    final sample = await _fanOutRelayFilters(
      relays.take(12).toList(),
      [
        {
          'kinds': [1],
          'limit': 24
        }
      ],
      relayTimeout: const Duration(seconds: 4),
      hardTimeout: const Duration(seconds: 6),
      maxEventsPerRelay: 24,
    );
    final verified = await compute(_verifyTrendingSample, sample.raw);
    debugLog(
        'MolStr: Trending sample ${sample.connected.length} responding relays, '
        '${sample.raw.length} received, ${verified.length} verified, '
        '${watch.elapsedMilliseconds} ms.');
    return RelayQueryResult(
      events: verified.map((item) => item.event).toList(),
      respondingRelays: sample.connected.length,
    );
  }

  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) {
    return queryEventsMulti([filter], relays);
  }

  /// Queries multiple NIP-01 filters in a single `REQ` subscription per relay.
  Future<RelayQueryResult> queryEventsMulti(
    List<Map<String, dynamic>> filters,
    List<String> relays,
  ) async {
    final fanOut = await _fanOutRelayFilters(
      relays,
      filters,
      relayTimeout: const Duration(seconds: 4),
      // Like Home, general reads budget readiness and collection separately
      // (4s each). Cover both phases so cold notification history is not
      // discarded at 6s and left waiting for a manual Refresh. Per-phase and
      // Tor budgets, quorum cancellation and canonical verification stay put.
      hardTimeout: const Duration(seconds: 9),
    );

    final verified = await compute(_verifyRawEvents, fanOut.raw);
    final byId = <String, NostrEvent>{};
    for (final item in verified) {
      byId.putIfAbsent(item.event.id, () => item.event);
    }

    return RelayQueryResult(
      events: byId.values.toList(),
      respondingRelays: fanOut.connected.length,
    );
  }

  /// NIP-01 query with verification, for internal use (not the feed).
  Future<List<NostrEvent>> fetchEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async {
    final raw = <_RawEvent>[];
    await Future.wait(relays.map((relayUrl) async {
      try {
        final events = await _queryRelay(
          relayUrl,
          filter,
          timeout: TorProxyService.isTorRoutingActive
              ? const Duration(seconds: 12)
              : const Duration(seconds: 4),
        ).timeout(TorProxyService.isTorRoutingActive
            ? const Duration(seconds: 26)
            : const Duration(seconds: 8));
        raw.addAll(events.map((e) => _RawEvent(e, relayUrl)));
      } catch (error) {
        debugLog('MolStr: query on $relayUrl failed: $error');
      }
    }));
    final verified = await compute(_verifyRawEvents, raw);
    return verified.map((item) => item.event).toList();
  }

  /// Fetches and tallies verified kind 1018 responses for [pollId].
  Future<PollResults> fetchPollResults(
    String pollId,
    List<String> relays, {
    String? myPubkey,
  }) async {
    final query = await queryEvents(
      {
        'kinds': [1018],
        '#e': [pollId],
        'limit': 500,
      },
      relays,
    );

    if (!query.reachedRelay) {
      return PollResults(
        optionCounts: const {},
        voterCount: 0,
        myResponses: const [],
        available: false,
      );
    }

    return buildPollResults(
      pollId: pollId,
      verifiedEvents: query.events,
      myPubkey: myPubkey,
    );
  }

  Future<List<Map<String, dynamic>>> _queryRelay(
    String relayUrl,
    Map<String, dynamic> filter, {
    Duration timeout = const Duration(seconds: 4),
  }) {
    return _queryRelayFilters(relayUrl, [filter], timeout: timeout);
  }

  /// Collects raw event JSON from one relay for one or more NIP-01 filters.
  Future<List<Map<String, dynamic>>> _queryRelayFilters(
    String relayUrl,
    List<Map<String, dynamic>> filters, {
    required Duration timeout,
    Future<void>? cancelSignal,
    int maxEvents = IngressLimits.maxQueryLimit,
  }) async {
    final targetUrl = tryNormalizeConnectableRelayUrl(
      relayUrl,
      torEnabled: TorProxyService.isTorRoutingActive,
    );
    if (targetUrl == null) {
      throw const FormatException('Blocked unsafe or unroutable relay URL.');
    }

    final torService = TorProxyService.activeInstalledService;
    final initialGen = torService?.routingGeneration;
    var routingChanged = false;
    var cancelledByQuorum = false;
    RoutedWebSocket? routed;
    final events = <Map<String, dynamic>>[];
    final subId = 'molstr${DateTime.now().microsecondsSinceEpoch}';
    // Group E3: never ask a relay for more than maxQueryLimit events, and
    // copy each filter so const/caller maps are never mutated in-place.
    final clampedFilters = [
      for (final filter in filters)
        filter.containsKey('limit')
            ? <String, dynamic>{
                ...filter,
                'limit': IngressLimits.clampLimit(filter['limit']),
              }
            : Map<String, dynamic>.of(filter),
    ];
    final done = Completer<void>();
    StreamSubscription<dynamic>? subscription;

    void finish() {
      if (!done.isCompleted) done.complete();
    }

    if (cancelSignal != null) {
      unawaited(cancelSignal.then((_) {
        if (!done.isCompleted) {
          cancelledByQuorum = true;
          routed?.abort();
          finish();
        }
      }));
    }

    VoidCallback? routingListener;
    if (torService != null) {
      routingListener = () {
        if (torService.routingGeneration != initialGen) {
          routingChanged = true;
          routed?.abort();
          finish();
        }
      };
      torService.addRoutingListener(routingListener);
    }

    try {
      routed = TorProxyService.connectInstalledCancellableWebSocket(
        Uri.parse(targetUrl),
      );
      if (routingChanged ||
          (torService != null && torService.routingGeneration != initialGen)) {
        throw const SocketException('Relay routing policy changed.');
      }

      await routed.channel.ready.timeout(timeout);
      if (routingChanged ||
          (torService != null && torService.routingGeneration != initialGen)) {
        throw const SocketException('Relay routing policy changed.');
      }

      subscription = routed.channel.stream.listen(
        (raw) {
          if (done.isCompleted || raw is! String) return;
          // Group E3: drop oversized frames before any parsing.
          if (!IngressLimits.acceptMessage(raw)) return;
          try {
            final message = safeJsonDecode(raw);
            if (message is! List || message.length < 2) return;
            final type = message[0];

            if (type == 'EVENT' && message.length >= 3 && message[1] == subId) {
              final rawEvent = message[2];
              if (rawEvent is Map<String, dynamic> &&
                  IngressLimits.acceptEvent(rawEvent)) {
                events.add(rawEvent);
                // Relays are untrusted and can ignore REQ limits. Bound the
                // total events retained from each subscription, too.
                if (events.length >= maxEvents) finish();
              }
            } else if ((type == 'EOSE' || type == 'CLOSED') &&
                message[1] == subId) {
              finish();
            }
          } catch (_) {
            // Ignore malformed messages from untrusted relays.
          }
        },
        onError: (_) => finish(),
        onDone: finish,
      );

      routed.channel.sink.add(jsonEncode(['REQ', subId, ...clampedFilters]));

      await done.future.timeout(timeout, onTimeout: () {});

      try {
        routed.channel.sink.add(jsonEncode(['CLOSE', subId]));
      } catch (_) {}

      if (routingChanged ||
          (torService != null && torService.routingGeneration != initialGen)) {
        throw const SocketException('Relay routing policy changed.');
      }
      if (cancelledByQuorum && events.isEmpty) {
        throw TimeoutException(
          'Relay straggler cut off after quorum.',
          timeout,
        );
      }
    } finally {
      if (torService != null && routingListener != null) {
        torService.removeRoutingListener(routingListener);
      }
      unawaited(subscription?.cancel());
      routed?.abort();
    }

    return events;
  }
}
