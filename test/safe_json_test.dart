import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/safe_json.dart';

void main() {
  group('safeJsonDecode (Group E2: hostile parsing)', () {
    test('decodes normal payloads', () {
      expect(safeJsonDecode('{"a": 1}'), equals({'a': 1}));
      expect(safeJsonDecode('[1, 2, 3]'), equals([1, 2, 3]));
      expect(safeJsonDecode('"plain string"'), equals('plain string'));
    });

    test('returns null for malformed JSON instead of throwing', () {
      expect(safeJsonDecode('{broken'), isNull);
      expect(safeJsonDecode(''), isNull);
      expect(safeJsonDecode('not json at all'), isNull);
    });

    test('rejects the deep-nesting stack-overflow attack', () {
      // 100k nested arrays: legal JSON, ~100 KB, crashes recursive parsers.
      final bomb = '[' * 100000 + ']' * 100000;
      expect(bomb.length, lessThan(1500000),
          reason: 'must hit depth, not length');
      expect(safeJsonDecode(bomb), isNull, reason: 'depth cap must reject');
    });

    test('accepts legitimately nested payloads', () {
      final event = '''
      ["EVENT", "sub", {"id": "a", "tags": [["e", "x"], ["p", "y"]]}]
      ''';
      final decoded = safeJsonDecode(event);
      expect(decoded, isA<List<dynamic>>());
    });

    test('rejects oversized payloads by length', () {
      final bigString = 'a' * 1500001;
      expect(safeJsonDecode('"$bigString"'), isNull);
      // and accepts one just under the cap
      final okString = 'a' * 100000;
      expect(safeJsonDecode('"$okString"'), isNotNull);
    });

    test('custom caps are respected', () {
      expect(safeJsonDecode('[[1]]', maxDepth: 1), isNull);
      expect(safeJsonDecode('[[1]]', maxDepth: 3), isNotNull);
      expect(safeJsonDecode('[1]', maxLength: 2), isNull);
    });

    test('depth scan runs fast on large shallow documents', () {
      // 1 MB of flat JSON must not take perceptible time (no quadratic scan).
      final flat = '[${List.filled(50000, '1').join(',')}]';
      final watch = Stopwatch()..start();
      safeJsonDecode(flat);
      watch.stop();
      expect(watch.elapsedMilliseconds, lessThan(500));
    });
  });
}
