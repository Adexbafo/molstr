import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'note_engagement.dart';

/// Account, credentials, configured relays and routing policy must all match.
/// This is a display-cache key, never signing or payment authorization.
typedef EngagementScope = ({
  Object identity,
  int generation,
  String? viewer,
  String relays,
  Object? route,
  int? routingGeneration,
});

/// Union exact membership, never infer overlap from changes in scalar totals.
/// Numeric-only callers retain a conservative lower bound. Zap attribution is
/// deliberately not reconciled here; the explicit receipt verifier owns it.
NoteEngagement? reconcileEngagement(
    NoteEngagement? snapshot, NoteEngagement? observed) {
  if (observed == null) return snapshot;
  if (snapshot == null) return observed;

  Set<String>? union(Set<String>? a, int aCount, Set<String>? b, int bCount) {
    if ((a == null && aCount != 0) || (b == null && bCount != 0)) {
      return null;
    }
    return Set<String>.unmodifiable({...?a, ...?b});
  }

  int count(Set<String>? members, int a, int b) =>
      math.max(members?.length ?? 0, math.max(a, b));

  final replies = union(snapshot.replyEventIds, snapshot.replies,
      observed.replyEventIds, observed.replies);
  final likes = union(snapshot.likeAuthors, snapshot.likes,
      observed.likeAuthors, observed.likes);
  final quotes = union(snapshot.quoteEventIds, snapshot.quotes,
      observed.quoteEventIds, observed.quotes);
  final reposts = union(snapshot.repostAuthors, snapshot.reposts,
      observed.repostAuthors, observed.reposts);
  return NoteEngagement(
    replies: count(replies, snapshot.replies, observed.replies),
    replyEventIds: replies,
    likes: count(likes, snapshot.likes, observed.likes),
    likeAuthors: likes,
    quotes: count(quotes, snapshot.quotes, observed.quotes),
    quoteEventIds: quotes,
    reposts: count(reposts, snapshot.reposts, observed.reposts),
    repostAuthors: reposts,
    zapSats: snapshot.zapSats,
    zapSenderNames: snapshot.zapSenderNames,
    zapSenders: snapshot.zapSenders,
  );
}

/// Bounded session observations, shared by cards using one relay service.
/// Only verified Thread memberships or explicitly accepted signed events enter
/// this cache. Smaller/incomplete relay snapshots are not deletion evidence.
/// Counts are observations, not authoritative totals. No persistence or retry.
class EngagementObservations extends ChangeNotifier {
  EngagementObservations({
    this.maxScopes = 4,
    this.maxTargets = 256,
    this.maxMembers = 512,
  }) {
    if (maxScopes < 1 || maxTargets < 1 || maxMembers < 1) {
      throw ArgumentError('Engagement observation bounds must be positive.');
    }
  }

  final int maxScopes;
  final int maxTargets;
  final int maxMembers;
  final _scopes = <EngagementScope, Map<String, NoteEngagement>>{};

  NoteEngagement? read(EngagementScope? scope, String target) =>
      scope == null ? null : _scopes[scope]?[target];

  void record(EngagementScope scope, String target, NoteEngagement snapshot) {
    final previous = read(scope, target);
    Set<String> members(Set<String>? a, Set<String>? b) =>
        Set<String>.unmodifiable({...?a, ...?b}.take(maxMembers));
    final replies = members(previous?.replyEventIds, snapshot.replyEventIds);
    final likes = members(previous?.likeAuthors, snapshot.likeAuthors);
    final quotes = members(previous?.quoteEventIds, snapshot.quoteEventIds);
    final reposts = members(previous?.repostAuthors, snapshot.repostAuthors);
    if (previous != null &&
        setEquals(previous.replyEventIds, replies) &&
        setEquals(previous.likeAuthors, likes) &&
        setEquals(previous.quoteEventIds, quotes) &&
        setEquals(previous.repostAuthors, reposts)) {
      return;
    }
    final targets = _scopes.remove(scope) ?? <String, NoteEngagement>{};
    targets.remove(target);
    targets[target] = NoteEngagement(
      replies: replies.length,
      replyEventIds: replies,
      likes: likes.length,
      likeAuthors: likes,
      quotes: quotes.length,
      quoteEventIds: quotes,
      reposts: reposts.length,
      repostAuthors: reposts,
    );
    while (targets.length > maxTargets) {
      targets.remove(targets.keys.first);
    }
    _scopes[scope] = targets;
    while (_scopes.length > maxScopes) {
      _scopes.remove(_scopes.keys.first);
    }
    notifyListeners();
  }
}
