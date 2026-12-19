import '../payments/zap_receipt.dart';
import 'nip19.dart';
import 'nostr_event.dart';

class ZapSenderInfo {
  const ZapSenderInfo(
      {required this.pubkey,
      required this.name,
      this.picture,
      required this.sats});
  final String pubkey;
  final String name;
  final String? picture;
  final int sats;
}

class NoteEngagement {
  const NoteEngagement({
    required this.replies,
    required this.likes,
    required this.reposts,
    this.quotes = 0,
    this.likeAuthors,
    this.replyEventIds,
    this.quoteEventIds,
    this.repostAuthors,
    this.zapSats = 0,
    this.zapSenderNames = const [],
    this.zapSenders = const [],
  });

  final int replies;

  /// Direct reply IDs behind this bounded relay count. Null for legacy callers
  /// that supplied numeric counts only; never guess overlap from total changes.
  final Set<String>? replyEventIds;
  final int likes;

  /// Unique positive-like authors in this bounded relay snapshot. Null means
  /// the caller supplied numeric counts without membership information.
  final Set<String>? likeAuthors;
  final int reposts;
  final int quotes;
  final Set<String>? quoteEventIds;
  final Set<String>? repostAuthors;
  final int zapSats;

  /// Display names of verified zap senders (day-3 beta #7: zap senders are
  /// public — the kind-9734 request inside the receipt names them). Names
  /// resolved through kind-0 profiles when available, else a short npub.
  final List<String> zapSenderNames;
  final List<ZapSenderInfo> zapSenders;
}

class NoteInteractions {
  const NoteInteractions({
    required this.replies,
    required this.quotes,
    required this.likes,
    required this.reposts,
    this.zaps = const [],
    required this.profiles,
    required this.eventRelays,
    required this.connectedRelays,
    required this.failedRelays,
  });

  final List<NostrEvent> replies;
  final List<NostrEvent> quotes;
  final List<NostrEvent> likes;
  final List<NostrEvent> reposts;
  final List<NostrEvent> zaps;
  final Map<String, ProfileMetadata> profiles;
  final Map<String, Set<String>> eventRelays;
  final List<String> connectedRelays;
  final List<String> failedRelays;

  int get totalZapSats => zaps.fold(
        0,
        (sum, event) => sum + (parseZapReceiptAmountMsats(event) ~/ 1000),
      );
}

int parseZapReceiptAmountMsats(NostrEvent event) {
  return validateZapReceipt(event)?.amountMsats ?? 0;
}

String formatSats(int sats) {
  if (sats >= 1000000) {
    final m = (sats / 1000000).toStringAsFixed(1);
    return '${m.endsWith('.0') ? m.substring(0, m.length - 2) : m}M';
  }
  if (sats >= 1000) {
    final k = (sats / 1000).toStringAsFixed(1);
    return '${k.endsWith('.0') ? k.substring(0, k.length - 2) : k}k';
  }
  return '$sats';
}

/// [senderNames] maps verified zap sender pubkeys to display names; unknown
/// senders fall back to a short npub.
Map<String, NoteEngagement> tallyNoteEngagement({
  required Iterable<String> noteIds,
  required Iterable<NostrEvent> verifiedEvents,
  Map<String, String> senderNames = const {},
  Map<String, ProfileMetadata> senderProfiles = const {},
}) {
  final ids = noteIds.toSet();

  final replyIds = <String, Set<String>>{
    for (final id in ids) id: <String>{},
  };
  final quoteIds = <String, Set<String>>{
    for (final id in ids) id: <String>{},
  };
  final likeAuthors = <String, Set<String>>{
    for (final id in ids) id: <String>{},
  };
  final repostAuthors = <String, Set<String>>{
    for (final id in ids) id: <String>{},
  };
  final zapReceipts = <String, Set<String>>{
    for (final id in ids) id: <String>{},
  };
  final zapSatsTotal = <String, int>{
    for (final id in ids) id: 0,
  };
  final zapSenderNamesById = <String, Set<String>>{
    for (final id in ids) id: <String>{},
  };

  final sendersById = <String, Map<String, int>>{for (final id in ids) id: {}};
  final seenEvents = <String>{};

  for (final event in verifiedEvents) {
    if (!seenEvents.add(event.id)) continue;

    if (event.kind == 1) {
      for (final tag in event.tags) {
        if (tag.length >= 2 && tag[0] == 'q' && ids.contains(tag[1])) {
          quoteIds[tag[1]]!.add(event.id);
        }
      }

      final parentId = directReplyTarget(event.tags);
      if (parentId != null && ids.contains(parentId)) {
        replyIds[parentId]!.add(event.id);
      }
    } else if (event.kind == 7) {
      if (event.content != '+' && event.content != '❤️') continue;
      final targetId = _lastEventReference(event.tags);
      if (targetId != null && ids.contains(targetId)) {
        likeAuthors[targetId]!.add(event.pubkey);
      }
    } else if (event.kind == 6 || event.kind == 16) {
      final targetId = _lastEventReference(event.tags);
      if (targetId != null && ids.contains(targetId)) {
        repostAuthors[targetId]!.add(event.pubkey);
      }
    } else if (event.kind == 9735) {
      final zap = validateZapReceipt(event);
      final target = zap?.eventId;
      if (target != null && ids.contains(target)) {
        if (zapReceipts[target]!.add(event.id)) {
          zapSatsTotal[target] =
              zapSatsTotal[target]! + (zap!.amountMsats ~/ 1000);
          zapSenderNamesById[target]!.add(
            senderNames[zap.senderPubkey] ?? _shortSender(zap.senderPubkey),
          );
          final senders = sendersById[target]!;
          senders[zap.senderPubkey] =
              (senders[zap.senderPubkey] ?? 0) + zap.amountMsats ~/ 1000;
        }
      }
    }
  }

  return {
    for (final id in ids)
      id: NoteEngagement(
        replies: replyIds[id]!.length,
        replyEventIds: Set<String>.unmodifiable(replyIds[id]!),
        likes: likeAuthors[id]!.length,
        likeAuthors: Set<String>.unmodifiable(likeAuthors[id]!),
        reposts: repostAuthors[id]!.length,
        quotes: quoteIds[id]!.length,
        quoteEventIds: Set<String>.unmodifiable(quoteIds[id]!),
        repostAuthors: Set<String>.unmodifiable(repostAuthors[id]!),
        zapSats: zapSatsTotal[id]!,
        zapSenderNames: zapSenderNamesById[id]!.toList()..sort(),
        zapSenders: [
          for (final entry in sendersById[id]!.entries)
            ZapSenderInfo(
                pubkey: entry.key,
                name: senderNames[entry.key] ?? _shortSender(entry.key),
                picture: senderProfiles[entry.key]?.picture,
                sats: entry.value),
        ]..sort((a, b) => a.name.compareTo(b.name)),
      ),
  };
}

String _shortSender(String pubkey) {
  final npub = Nip19.npubFromHex(pubkey);
  return npub.length > 18
      ? '${npub.substring(0, 10)}…${npub.substring(npub.length - 6)}'
      : npub;
}

NoteInteractions buildNoteInteractions({
  required String targetId,
  required Iterable<NostrEvent> verifiedEvents,
  required Map<String, ProfileMetadata> profiles,
  required Map<String, Set<String>> eventRelays,
  required List<String> connectedRelays,
  required List<String> failedRelays,
}) {
  final repliesById = <String, NostrEvent>{};
  final quotesById = <String, NostrEvent>{};
  final likesByAuthor = <String, NostrEvent>{};
  final repostsByAuthor = <String, NostrEvent>{};
  final zapsById = <String, NostrEvent>{};
  final seenEvents = <String>{};

  for (final event in verifiedEvents) {
    if (!seenEvents.add(event.id)) continue;

    if (event.kind == 1) {
      final isQuote = event.tags.any(
        (tag) => tag.length >= 2 && tag[0] == 'q' && tag[1] == targetId,
      );
      if (isQuote) {
        quotesById.putIfAbsent(event.id, () => event);
      }

      if (directReplyTarget(event.tags) == targetId) {
        repliesById.putIfAbsent(event.id, () => event);
      }
    } else if (event.kind == 7) {
      if (event.content != '+' && event.content != '❤️') continue;
      if (_lastEventReference(event.tags) != targetId) continue;

      final existing = likesByAuthor[event.pubkey];
      if (existing == null || event.createdAt > existing.createdAt) {
        likesByAuthor[event.pubkey] = event;
      }
    } else if (event.kind == 6 || event.kind == 16) {
      if (_lastEventReference(event.tags) != targetId) continue;

      final existing = repostsByAuthor[event.pubkey];
      if (existing == null || event.createdAt > existing.createdAt) {
        repostsByAuthor[event.pubkey] = event;
      }
    } else if (event.kind == 9735) {
      final zap = validateZapReceipt(event);
      if (zap?.eventId == targetId) {
        zapsById.putIfAbsent(event.id, () => event);
      }
    }
  }

  final replies = repliesById.values.toList()
    ..sort((a, b) {
      final newest = b.createdAt.compareTo(a.createdAt);
      return newest != 0 ? newest : a.id.compareTo(b.id);
    });
  final quotes = quotesById.values.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final likes = likesByAuthor.values.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final reposts = repostsByAuthor.values.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final zaps = zapsById.values.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  return NoteInteractions(
    replies: replies,
    quotes: quotes,
    likes: likes,
    reposts: reposts,
    zaps: zaps,
    profiles: profiles,
    eventRelays: eventRelays,
    connectedRelays: connectedRelays,
    failedRelays: failedRelays,
  );
}

String? _lastEventReference(List<List<String>> tags) {
  for (final tag in tags.reversed) {
    if (tag.length >= 2 && tag[0] == 'e') return tag[1];
  }
  return null;
}

String? directReplyTarget(List<List<String>> tags) {
  final references =
      tags.where((tag) => tag.length >= 2 && tag[0] == 'e').toList();

  for (final tag in references.reversed) {
    if (tag.length >= 4 && tag[3] == 'reply') return tag[1];
  }

  for (final tag in references.reversed) {
    if (tag.length < 4 || tag[3].isEmpty) return tag[1];
  }

  if (references.length == 1 &&
      references.single.length >= 4 &&
      references.single[3] == 'root') {
    return references.single[1];
  }

  return null;
}
