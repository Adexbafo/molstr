import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/features/games/game_service.dart';

void main() {
  group('GameDiscovery.mergedRelays', () {
    test('empty user list yields exactly the built-in discovery relays', () {
      final merged = GameDiscovery.mergedRelays(const []);
      expect(merged, GameDiscovery.relays);
      expect(merged, isNotEmpty);
    });

    test('user relays come first, discovery relays fill in after', () {
      final merged = GameDiscovery.mergedRelays([
        'wss://my-private.relay',
        'wss://another.example',
      ]);
      expect(merged.take(2), [
        'wss://my-private.relay',
        'wss://another.example',
      ]);
      expect(merged.skip(2), GameDiscovery.relays);
    });

    test('duplicates between user and discovery relays are removed', () {
      final merged = GameDiscovery.mergedRelays([
        'wss://relay.damus.io',
        'wss://mine.example',
      ]);
      expect(merged.where((r) => r == 'wss://relay.damus.io').length, 1);
      expect(merged.first, 'wss://relay.damus.io');
      expect(merged.contains('wss://mine.example'), isTrue);
    });

    test('duplicate entries within the user list are removed', () {
      final merged = GameDiscovery.mergedRelays([
        'wss://mine.example',
        'wss://mine.example',
      ]);
      expect(merged.where((r) => r == 'wss://mine.example').length, 1);
    });

    test('does not mutate the input list', () {
      final user = <String>['wss://mine.example'];
      GameDiscovery.mergedRelays(user);
      expect(user, ['wss://mine.example']);
    });
  });

  group('GameDiscovery.listingFilters (NIP-89 coverage fix)', () {
    test('queries the standard NIP-89 game handler (#d=game)', () {
      final filters = GameDiscovery.listingFilters;
      final dFilters = filters.where((f) => f['#d'] != null).toList();
      expect(dFilters, isNotEmpty);
      expect(dFilters.first['#d'], contains('game'));
      expect(dFilters.first['kinds'], contains(31990));
    });

    test('still queries MolStr-tagged listings', () {
      final filters = GameDiscovery.listingFilters;
      expect(
        filters.any(
          (f) => f['#t'] != null && (f['#t'] as List).contains('nostr-game'),
        ),
        isTrue,
      );
      expect(
        filters.any(
          (f) => f['#t'] != null && (f['#t'] as List).contains('game'),
        ),
        isTrue,
      );
    });

    test('every filter is bounded by a limit', () {
      for (final filter in GameDiscovery.listingFilters) {
        expect(filter['limit'], isNotNull);
        expect((filter['limit'] as int), lessThanOrEqualTo(500));
      }
    });
  });

  group('GameDiscovery.listingFilters (day-3 beta #5)', () {
    test('queries well-known game handler d values directly', () {
      final filters = GameDiscovery.listingFilters;
      final dFilters = filters.where((f) => f['#d'] != null).toList();
      final known = dFilters.where(
        (f) => (f['#d'] as List).contains('chess'),
      );
      expect(known, isNotEmpty);
      expect(
        known.first['#d'],
        containsAll(GameDiscovery.knownGameDValues),
      );
    });

    test('knownGameDValues is non-empty and leads with game', () {
      expect(GameDiscovery.knownGameDValues, isNotEmpty);
      expect(GameDiscovery.knownGameDValues.first, 'game');
    });
  });
}
