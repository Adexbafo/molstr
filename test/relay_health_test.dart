import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/relay_health.dart';

RelayHealth _ok(String relay, int ms) =>
    RelayHealth(relay: relay, ok: true, latencyMs: ms);

RelayHealth _fail(String relay, String error) =>
    RelayHealth(relay: relay, ok: false, error: error);

void main() {
  group('RelayHealth sorting (status pane list order)', () {
    test('healthy relays sort before failures', () {
      final sorted = RelayHealth.sorted([
        _fail('wss://down.example', 'Unreachable'),
        _ok('wss://slow.example', 900),
      ]);
      expect(sorted.first.ok, isTrue);
      expect(sorted.last.ok, isFalse);
    });

    test('faster relays sort first', () {
      final sorted = RelayHealth.sorted([
        _ok('wss://slow.example', 900),
        _ok('wss://fast.example', 45),
        _ok('wss://mid.example', 200),
      ]);
      expect(
        sorted.map((r) => r.relay).toList(),
        [
          'wss://fast.example',
          'wss://mid.example',
          'wss://slow.example',
        ],
      );
    });

    test('failures sort deterministically among themselves', () {
      final sorted = RelayHealth.sorted([
        _fail('wss://z.example', 'Timed out'),
        _fail('wss://a.example', 'Unreachable'),
      ]);
      expect(sorted.map((r) => r.relay).toList(), [
        'wss://a.example',
        'wss://z.example',
      ]);
    });

    test('sorted does not mutate the input list', () {
      final input = [_ok('wss://b.example', 100), _ok('wss://a.example', 50)];
      RelayHealth.sorted(input);
      expect(input.first.relay, 'wss://b.example');
    });
  });
}
