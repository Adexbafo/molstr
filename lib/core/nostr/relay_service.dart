import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../network/tor_proxy_service.dart';
import '../payments/zap_receipt.dart';
import 'nostr_event.dart';
import 'note_engagement.dart';
import 'poll_results.dart';
import 'ingress_limits.dart';
import '../log.dart';
import 'safe_json.dart';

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
  RelayService({SharedPreferences? preferences}) : _preferences = preferences;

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
    return List<String>.from(stored);
  }

  Future<void> saveRelays(List<String> relays) async {
    final prefs = _preferences;
    if (prefs == null) {
      throw StateError('Preferences unavailable');
    }
    final saved = await prefs.setStringList(_relaysKey, relays);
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

    await Future.wait(relays.map((relayUrl) async {
      WebSocketChannel? channel;
      StreamSubscription<dynamic>? subscription;

      try {
        channel = TorProxyService.connectInstalledWebSocket(
          Uri.parse(relayUrl),
        );
        final ready = channel.ready;
        ready.ignore();
        await ready.timeout(timeout);

        final done = Completer<String>();

        subscription = channel.stream.listen(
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

        channel.sink.add(jsonEncode(['EVENT', event.toJson()]));

        results[relayUrl] =
            await done.future.timeout(timeout, onTimeout: () => 'timeout');
        debugLog('MolStr: publish -> $relayUrl: ${results[relayUrl]}');
      } catch (error) {
        results[relayUrl] = 'failed';
        debugLog('MolStr: publish failed on $relayUrl: $error');
      } finally {
        final status = results[relayUrl];
        if (status != null && onRelayResult != null) {
          try {
            onRelayResult(relayUrl, status);
          } catch (_) {/* Observer cannot interrupt delivery. */}
        }
        unawaited(subscription?.cancel());
        final sink = channel?.sink;
        if (sink != null) {
          try {
            sink.add(jsonEncode(['CLOSE', event.id]));
          } catch (_) {}
          unawaited(sink.close().catchError((_) {}));
        }
      }
    }));

    return results;
  }

  static String normalizeRelayUrl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Enter a relay URL.');
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
      throw const FormatException('Invalid relay URL.');
    }

    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final isLoopback =
        host == 'localhost' || host == '127.0.0.1' || host == '::1';

    if (scheme != 'wss' && !(scheme == 'ws' && isLoopback)) {
      throw const FormatException(
        'Use wss:// for remote relays (ws:// is only allowed for localhost).',
      );
    }

    if (uri.userInfo.isNotEmpty || uri.hasFragment) {
      throw const FormatException(
        'Relay URL must not include credentials or #fragments.',
      );
    }

    final formattedHost = host.contains(':') ? '[$host]' : host;
    final normalizedPath = uri.path == '/' ? '' : uri.path;
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    final queryPart = uri.hasQuery ? '?${uri.query}' : '';

    return '$scheme://$formattedHost$portPart$normalizedPath$queryPart';
  }

  Future<FeedResult> fetchFeed(
    List<String> relays, {
    int limit = 20,
    void Function(String status)? onStatus,
    List<String>? authors,
  }) async {
    final connectedRelays = <String>[];
    final failedRelays = <String>[];
    final rawNotes = <_RawEvent>[];

    onStatus?.call('Connecting to ${relays.length} relay(s)...');

    await Future.wait(
      relays.map((relayUrl) async {
        try {
          final filter = <String, dynamic>{
            'kinds': [1, 1068, 30023],
            'limit': limit,
          };
          if (authors != null) {
            filter['authors'] = authors;
          }
          final events = await _queryRelay(
            relayUrl,
            filter,
            timeout: const Duration(seconds: 4),
          ).timeout(const Duration(seconds: 8));

          connectedRelays.add(relayUrl);
          rawNotes.addAll(events.map((e) => _RawEvent(e, relayUrl)));
          debugLog('MolStr: $relayUrl returned ${events.length} notes');
        } catch (error) {
          failedRelays.add(relayUrl);
          debugLog('MolStr: $relayUrl failed: $error');
        }
      }),
    );

    onStatus?.call('Verifying ${rawNotes.length} notes...');
    final verifiedNotes = await compute(_verifyRawEvents, rawNotes);

    final notesById = <String, NostrEvent>{};
    final pollsById = <String, NostrEvent>{};
    final articlesByKey = <String, NostrEvent>{};
    final noteRelays = <String, Set<String>>{};

    for (final item in verifiedNotes) {
      final event = item.event;
      noteRelays.putIfAbsent(event.id, () => <String>{}).add(item.relay);

      switch (event.kind) {
        case 1:
          notesById.putIfAbsent(event.id, () => event);
        case 1068:
          pollsById.putIfAbsent(event.id, () => event);
        case 30023:
          // Parametrized replaceable: dedupe by author + d tag, newest wins.
          final key = '${event.pubkey}|${event.dTag}';
          final existing = articlesByKey[key];
          if (existing == null || event.createdAt > existing.createdAt) {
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
    final profiles = <String, ProfileMetadata>{};
    if (relays.isEmpty || authors.isEmpty) return profiles;

    final raw = <_RawEvent>[];
    await Future.wait(relays.map((relayUrl) async {
      try {
        final events = await _queryRelay(
          relayUrl,
          {
            'kinds': [0],
            'authors': authors,
          },
          timeout: const Duration(seconds: 4),
        ).timeout(const Duration(seconds: 8));
        raw.addAll(events.map((e) => _RawEvent(e, relayUrl)));
      } catch (error) {
        debugLog('MolStr: profile query on $relayUrl failed: $error');
      }
    }));

    final verified = await compute(_verifyRawEvents, raw);
    for (final item in verified) {
      final profile = ProfileMetadata.fromKind0(item.event);
      if (profile == null) continue;
      final existing = profiles[profile.pubkey];
      if (existing == null || profile.createdAt > existing.createdAt) {
        profiles[profile.pubkey] = profile;
      }
    }

    debugLog(
      'MolStr: ${profiles.length} verified profiles from '
      '${raw.length} raw for ${authors.length} authors',
    );
    return profiles;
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
          timeout: const Duration(seconds: 4),
        ).timeout(const Duration(seconds: 8));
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
    for (final item in verified) {
      if (item.event.kind != 1) continue;
      byId.putIfAbsent(item.event.id, () => item.event);
      noteRelays.putIfAbsent(item.event.id, () => <String>{}).add(item.relay);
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

    final raw = <_RawEvent>[];
    final responding = <String>[];

    await Future.wait(relays.map((relayUrl) async {
      try {
        final events = await _queryRelayFilters(
          relayUrl,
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
          timeout: const Duration(seconds: 5),
        ).timeout(const Duration(seconds: 6));

        raw.addAll(events.map((event) => _RawEvent(event, relayUrl)));
        responding.add(relayUrl);
      } catch (error) {
        debugLog(
          'MolStr: interaction query on $relayUrl failed: $error',
        );
      }
    }));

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
    final connected = <String>[];
    final failed = <String>[];
    final raw = <_RawEvent>[];

    await Future.wait(relays.map((relayUrl) async {
      try {
        final events = await _queryRelayFilters(
          relayUrl,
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
          timeout: const Duration(seconds: 6),
        ).timeout(const Duration(seconds: 12));
        connected.add(relayUrl);
        raw.addAll(events.map((event) => _RawEvent(event, relayUrl)));
      } catch (error) {
        failed.add(relayUrl);
        debugLog('MolStr: interactions query on $relayUrl failed: $error');
      }
    }));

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

  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async {
    final raw = <_RawEvent>[];
    var responding = 0;

    await Future.wait(relays.map((relayUrl) async {
      try {
        final events = await _queryRelay(
          relayUrl,
          filter,
          timeout: const Duration(seconds: 4),
        ).timeout(const Duration(seconds: 12));
        raw.addAll(events.map((event) => _RawEvent(event, relayUrl)));
        responding++;
      } catch (error) {
        debugLog('MolStr: query on $relayUrl failed: $error');
      }
    }));

    final verified = await compute(_verifyRawEvents, raw);
    final byId = <String, NostrEvent>{};
    for (final item in verified) {
      byId.putIfAbsent(item.event.id, () => item.event);
    }

    return RelayQueryResult(
      events: byId.values.toList(),
      respondingRelays: responding,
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
          timeout: const Duration(seconds: 4),
        ).timeout(const Duration(seconds: 8));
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
  }) async {
    final channel =
        TorProxyService.connectInstalledWebSocket(Uri.parse(relayUrl));
    final events = <Map<String, dynamic>>[];
    final subId = 'molstr${DateTime.now().microsecondsSinceEpoch}';
    // Group E3: never ask a relay for more than maxQueryLimit events.
    final clampedFilters = [
      for (final filter in filters)
        filter.containsKey('limit')
            ? (filter..['limit'] = IngressLimits.clampLimit(filter['limit']))
            : filter,
    ];
    final done = Completer<void>();
    StreamSubscription<dynamic>? subscription;

    void finish() {
      if (!done.isCompleted) done.complete();
    }

    try {
      await channel.ready.timeout(timeout);

      subscription = channel.stream.listen(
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
                if (events.length >= IngressLimits.maxQueryLimit) finish();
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

      channel.sink.add(jsonEncode(['REQ', subId, ...clampedFilters]));

      await done.future.timeout(timeout, onTimeout: () {});

      try {
        channel.sink.add(jsonEncode(['CLOSE', subId]));
      } catch (_) {}
    } finally {
      unawaited(subscription?.cancel());
      unawaited(channel.sink.close().catchError((_) {}));
    }

    return events;
  }
}
