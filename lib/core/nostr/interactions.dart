import 'dart:convert';
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../network/tor_proxy_service.dart';
import '../text/hashtags.dart';
import 'feed_curation.dart';
import 'engagement_observations.dart';
import 'note_engagement.dart';
import 'identity_service.dart';
import 'nip19.dart';
import 'nostr_event.dart';
import 'relay_service.dart';

/// A relay may have received an event even if its acknowledgement was lost.
class PublishOutcomeUnknown implements Exception {
  const PublishOutcomeUnknown();
}

class LikePublishResult {
  const LikePublishResult({
    required this.acceptedRelays,
    required this.authorPubkey,
  });
  final int acceptedRelays;
  final String authorPubkey;
}

class Interactions {
  Interactions({
    required this.identityService,
    required this.relayService,
    required this.relays,
    required this.preferences,
    required this.canSign,
    this.torProxyService,
    this.onPublished,
    this.wotSnapshot,
    this.onWotUpdated,
    this.moderationViewer,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  final SharedPreferences preferences;
  final bool canSign;
  final TorProxyService? torProxyService;
  final VoidCallback? onPublished;
  final WebOfTrustSnapshot? wotSnapshot;
  final void Function(WebOfTrustSnapshot snapshot)? onWotUpdated;

  /// Display-only account snapshot supplied by the shell. Never signing or
  /// payment authority. Null preserves compatibility for standalone scopes.
  final ({String? pubkey, bool loading, int generation})? moderationViewer;

  EngagementScope? get engagementScope {
    final viewer = moderationViewer;
    if (identityService.isMutatingCredentials ||
        (viewer != null &&
            (viewer.loading ||
                viewer.generation != identityService.mutationGeneration))) {
      return null;
    }
    final configured = relays.toSet().toList()..sort();
    final route = torProxyService ?? TorProxyService.activeInstalledService;
    return (
      identity: identityService,
      generation: identityService.mutationGeneration,
      viewer: viewer?.pubkey,
      relays: jsonEncode(configured),
      route: route,
      routingGeneration: route?.routingGeneration,
    );
  }

  /// Caller captured [scope] before an asynchronous operation. Reject late
  /// account/credential/relay/routing completions rather than re-attributing.
  bool isEngagementScopeCurrent(EngagementScope? scope) =>
      scope != null && scope == engagementScope;

  void observeThread(
      EngagementScope? scope, String target, NoteInteractions data) {
    if (scope == null || !isEngagementScopeCurrent(scope)) return;
    final counts = tallyNoteEngagement(noteIds: [
      target
    ], verifiedEvents: [
      ...data.replies,
      ...data.quotes,
      ...data.likes,
      ...data.reposts,
    ]);
    relayService.engagementObservations.record(scope, target, counts[target]!);
  }

  void _observeAccepted(EngagementScope? scope, NostrEvent event) {
    if (scope == null ||
        !isEngagementScopeCurrent(scope) ||
        (scope.viewer != null && scope.viewer != event.pubkey)) {
      return;
    }
    final targets = <String>{
      for (final tag in event.tags)
        if (tag.length >= 2 && (tag[0] == 'e' || tag[0] == 'q')) tag[1],
    };
    final counts =
        tallyNoteEngagement(noteIds: targets, verifiedEvents: [event]);
    for (final entry in counts.entries) {
      // Ignore root/mention references that are not direct interactions.
      final count = entry.value;
      if (count.replies + count.likes + count.quotes + count.reposts == 0) {
        continue;
      }
      relayService.engagementObservations.record(scope, entry.key, count);
    }
  }

  static const likedKey = 'interactions.liked';
  static const repostedKey = 'interactions.reposted';

  String? _lastLikeAuthor;
  int? _lastLikeGeneration;

  bool isLiked(String id, {String? pubkey}) {
    final viewer = moderationViewer;
    if (identityService.isMutatingCredentials) return false;
    String? author;
    if (viewer != null) {
      if (viewer.loading ||
          viewer.generation != identityService.mutationGeneration) {
        return false;
      }
      author = viewer.pubkey;
    } else {
      author = pubkey ??
          (_lastLikeGeneration == identityService.mutationGeneration
              ? _lastLikeAuthor
              : null);
    }
    // Legacy global markers cannot safely be attributed to any one account.
    return author != null &&
        _list('$likedKey.${author.toLowerCase()}').contains(id);
  }

  bool isReposted(String id) => _list(repostedKey).contains(id);

  List<String> _list(String key) => preferences.getStringList(key) ?? const [];

  Future<void> _remember(String key, String id) async {
    final next = [..._list(key).where((e) => e != id), id];
    final trimmed =
        next.length > 2000 ? next.sublist(next.length - 2000) : next;
    await preferences.setStringList(key, trimmed);
  }

  Future<int> _publish(NostrEvent event) async {
    // Start every relay publish as before, but unblock the UI once any one
    // relay explicitly accepts the exact signed event. Remaining requests keep
    // running; a timeout alone is never treated as success or definite failure.
    final first = Completer<int>();
    void onResult(String relay, String status) {
      if (status == 'ok' && !first.isCompleted) first.complete(1);
    }

    try {
      final pending =
          relayService.publishEvent(event, relays, onRelayResult: onResult);
      unawaited(pending.then((results) {
        if (first.isCompleted) return;
        final accepted = results.values.where((v) => v == 'ok').length;
        if (accepted > 0) {
          first.complete(accepted);
        } else if (results.values.any((v) =>
            v == 'timeout' || v == 'failed' || v == 'connection closed')) {
          first.completeError(const PublishOutcomeUnknown());
        } else {
          first.complete(0);
        }
      }, onError: (Object error, StackTrace stack) {
        if (!first.isCompleted) first.completeError(error, stack);
      }));
      final accepted = await first.future;
      if (accepted > 0) onPublished?.call();
      return accepted;
    } catch (_) {
      rethrow;
    }
  }

  /// NIP-25 reaction.
  Future<int> like(NostrEvent target) async =>
      (await likeWithResult(target)).acceptedRelays;

  Future<LikePublishResult> likeWithResult(NostrEvent target) async {
    final generation = identityService.mutationGeneration;
    final observationScope = engagementScope;
    final event = await identityService.signEvent(
      kind: 7,
      content: '+',
      tags: [
        ['e', target.id],
        ['p', target.pubkey],
        ['k', '${target.kind}'],
      ],
    );
    final ok = await _publish(event);
    if (ok > 0) {
      _observeAccepted(observationScope, event);
      // Attribute the marker to the actual signed author, not a viewer that
      // might have switched while relay publication was pending.
      await _remember('$likedKey.${event.pubkey}', target.id);
      _lastLikeAuthor = event.pubkey;
      _lastLikeGeneration = generation;
    }
    return LikePublishResult(acceptedRelays: ok, authorPubkey: event.pubkey);
  }

  /// NIP-18 repost: kind 6 for text notes, kind 16 for other kinds.
  Future<int> repost(NostrEvent target) async {
    final observationScope = engagementScope;
    final hint = relays.isNotEmpty ? relays.first : '';
    final isNote = target.kind == 1;
    final event = await identityService.signEvent(
      kind: isNote ? 6 : 16,
      content: jsonEncode(target.toJson()),
      tags: [
        ['e', target.id, hint],
        ['p', target.pubkey],
        if (!isNote) ['k', '${target.kind}'],
      ],
    );
    final ok = await _publish(event);
    if (ok > 0) {
      _observeAccepted(observationScope, event);
      await _remember(repostedKey, target.id);
    }
    return ok;
  }

  /// NIP-18 quote note: kind 1 with a `q` tag and `nostr:note1...` reference.
  Future<int> quote(NostrEvent target, String commentary) async {
    final observationScope = engagementScope;
    final trimmed = commentary.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Enter text for your quote note.');
    }

    final noteRef = Nip19.encodeKey('note', target.id);
    final hint = relays.isNotEmpty ? relays.first : '';
    final event = await identityService.signEvent(
      kind: 1,
      content: '$trimmed\n\nnostr:$noteRef',
      tags: [
        ...quoteTags(target, relayHint: hint),
        ...Hashtags.extract(trimmed).map((t) => ['t', t]),
      ],
    );
    final accepted = await _publish(event);
    if (accepted > 0) _observeAccepted(observationScope, event);
    return accepted;
  }

  /// NIP-88 vote on a kind 1068 poll (kind 1018 response).
  ///
  /// One `response` tag is written per chosen option code.
  Future<int> votePoll(NostrEvent poll, List<String> responseCodes) async {
    if (responseCodes.isEmpty) {
      throw const FormatException('Select at least one option.');
    }
    final hint = relays.isNotEmpty ? relays.first : '';
    final event = await identityService.signEvent(
      kind: 1018,
      content: '',
      tags: [
        ['e', poll.id, hint],
        ['p', poll.pubkey],
        for (final code in responseCodes) ['response', code],
      ],
    );
    return _publish(event);
  }

  /// NIP-10 reply to a kind-1 note.
  Future<int> reply(NostrEvent parent, String content) async {
    final observationScope = engagementScope;
    final event = await identityService.signEvent(
      kind: 1,
      content: content,
      tags: [
        ...replyTags(parent),
        ...Hashtags.extract(content).map((t) => ['t', t]),
      ],
    );
    final accepted = await _publish(event);
    if (accepted > 0 && isEngagementScopeCurrent(observationScope)) {
      _observeAccepted(observationScope, event);
      relayService.acceptedReplies.recordAccepted(event);
    }
    return accepted;
  }

  static List<List<String>> quoteTags(
    NostrEvent target, {
    String relayHint = '',
  }) {
    return [
      ['q', target.id, relayHint, target.pubkey],
      ['p', target.pubkey],
    ];
  }

  /// Builds NIP-10 marked e/p tags for replying to [parent].
  static List<List<String>> replyTags(NostrEvent parent) {
    String? rootId;
    for (final tag in parent.tags) {
      if (tag.length >= 4 && tag[0] == 'e' && tag[3] == 'root') {
        rootId = tag[1];
        break;
      }
    }

    final pubkeys = <String>{
      parent.pubkey,
      for (final tag in parent.tags)
        if (tag.length >= 2 && tag[0] == 'p') tag[1],
    };

    return [
      if (rootId != null) ...[
        ['e', rootId, '', 'root'],
        ['e', parent.id, '', 'reply'],
      ] else
        ['e', parent.id, '', 'root'],
      for (final p in pubkeys) ['p', p],
    ];
  }

  Future<void> clearLocalState() async {
    for (final key in preferences
        .getKeys()
        .where(
          (key) => key == likedKey || key.startsWith('$likedKey.'),
        )
        .toList()) {
      await preferences.remove(key);
    }
    _lastLikeAuthor = null;
    _lastLikeGeneration = null;
    await preferences.remove(repostedKey);
  }
}

/// Makes [Interactions] available to note cards anywhere below it.
class InteractionsScope extends InheritedWidget {
  const InteractionsScope({
    super.key,
    required this.interactions,
    required super.child,
  });

  final Interactions interactions;

  static Interactions? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<InteractionsScope>()
      ?.interactions;

  @override
  bool updateShouldNotify(InteractionsScope oldWidget) =>
      oldWidget.interactions != interactions;
}
