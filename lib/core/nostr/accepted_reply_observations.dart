import 'package:flutter/foundation.dart';

import 'nostr_event.dart';
import 'note_engagement.dart' show directReplyTarget;

typedef _ReplyKey = ({String author, String parent});

/// Bounded, in-memory display observations shared by cards using one relay
/// service. Only record a locally signed reply after explicit relay acceptance.
/// Never signing/payment authority, a durable journal, or permission to retry.
class AcceptedReplyObservations extends ChangeNotifier {
  AcceptedReplyObservations({this.maxEvents = 512}) {
    if (maxEvents < 1) throw ArgumentError.value(maxEvents, 'maxEvents');
  }

  final int maxEvents;
  final _order = <String, _ReplyKey>{};
  final _byTarget = <_ReplyKey, Set<String>>{};

  int get length => _order.length;

  Set<String> idsFor(String author, String parent) =>
      _byTarget[(author: author, parent: parent)] ?? const <String>{};

  void recordAccepted(NostrEvent reply) {
    if (reply.kind != 1) return;
    final parent = directReplyTarget(reply.tags);
    if (parent == null || _order.containsKey(reply.id)) return;
    final key = (author: reply.pubkey, parent: parent);
    _order[reply.id] = key;
    _byTarget[key] =
        Set<String>.unmodifiable({...idsFor(key.author, key.parent), reply.id});
    while (_order.length > maxEvents) {
      final oldestId = _order.keys.first;
      final oldestKey = _order.remove(oldestId)!;
      final remaining = {..._byTarget[oldestKey]!}..remove(oldestId);
      if (remaining.isEmpty) {
        _byTarget.remove(oldestKey);
      } else {
        _byTarget[oldestKey] = Set<String>.unmodifiable(remaining);
      }
    }
    notifyListeners();
  }
}
