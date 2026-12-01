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
}
