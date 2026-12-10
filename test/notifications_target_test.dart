import 'package:flutter_test/flutter_test.dart';

import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/live_subscription.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/notifications/notifications_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  NostrEvent signed(
    String keyByte,
    int kind,
    String content,
    int createdAt, {
    List<List<String>> tags = const [],
  }) {
    return NostrEvent.sign(
      privateKeyHex: List.filled(32, keyByte).join(),
      kind: kind,
      content: content,
      createdAt: createdAt,
      tags: tags,
    );
  }

  test(
      'unverified zaps cannot appear as notifications or increment live unread',
      () {
    final target = signed('11', 1, 'target', 1700000000);
    final receipt = signed('22', 9735, '', 1700000001, tags: [
      ['p', target.pubkey],
      ['e', target.id],
    ]);
    final like = signed('33', 7, '+', 1700000002, tags: [
      ['p', target.pubkey],
      ['e', target.id],
    ]);
    expect(collapseNotifications([receipt, like], target.pubkey), [like]);
    expect(
        notificationLiveFilter(target.pubkey)['kinds'], isNot(contains(9735)));
  });

  group('resolveNotificationTarget (day-3 beta #2)', () {
    test('reply notification opens the ORIGINAL note, not the reply', () async {
      SharedPreferences.setMockInitialValues({});
      final service = _FakeRelayService();
      final original = signed('11', 1, 'Original note', 1700000000);
      final reply = signed(
        '22',
        1,
        'Nice note!',
        1700000001,
        tags: [
          ['e', original.id, '', 'reply'],
          ['p', original.pubkey],
        ],
      );
      service.map[original.id] = original;

      final target = await resolveNotificationTarget(
        reply,
        relayService: service,
        relays: ['wss://example.com'],
      );

      // The thread must open with the parent, not the reply.
      expect(target?.id, original.id);
      expect(target?.content, 'Original note');
    });

    test('falls back to the reply when the original is missing', () async {
      SharedPreferences.setMockInitialValues({});
      final service = _FakeRelayService();

      final reply = signed(
        '22',
        1,
        'Nice note!',
        1700000001,
        tags: [
          ['e', 'deadbeef' * 8, '', 'reply'],
          ['p', 'pubkey'],
        ],
      );

      final target = await resolveNotificationTarget(
        reply,
        relayService: service,
        relays: ['wss://example.com'],
      );

      expect(target?.id, reply.id);
    });

    test('non-reply notification opens the referenced note', () async {
      SharedPreferences.setMockInitialValues({});
      final service = _FakeRelayService();
      final note = signed('33', 1, 'Liked note', 1700000002);
      service.map[note.id] = note;

      final like = signed(
        '44',
        7,
        '+',
        1700000003,
        tags: [
          ['e', note.id],
          ['p', note.pubkey],
        ],
      );

      final target = await resolveNotificationTarget(
        like,
        relayService: service,
        relays: ['wss://example.com'],
      );

      expect(target?.id, note.id);
    });
  });
}

/// Fake RelayService that answers queryEvents from a fixed map.
class _FakeRelayService extends RelayService {
  _FakeRelayService() : super(preferences: null);

  final map = <String, NostrEvent>{};

  @override
  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async {
    final ids = (filter['ids'] as List?)?.cast<String>() ?? const [];
    final hits = ids.where(map.containsKey).map((id) => map[id]!).toList();
    return RelayQueryResult(events: hits, respondingRelays: relays.length);
  }
}
