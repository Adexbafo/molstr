import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/ingress_limits.dart';

Map<String, dynamic> _event({
  Object? content = 'hello',
  int tagCount = 2,
  int tagValueLength = 10,
}) {
  return {
    'id': 'a' * 64,
    'pubkey': 'b' * 64,
    'created_at': 1700000000,
    'kind': 1,
    'content': content,
    'tags': List.generate(
      tagCount,
      (_) => ['e', 'x' * tagValueLength],
    ),
    'sig': 'c' * 128,
  };
}

void main() {
  group('IngressLimits (Group E3: size & rate caps)', () {
    test('acceptMessage bounds the raw frame', () {
      expect(IngressLimits.acceptMessage('x' * 1000000), isTrue);
      expect(IngressLimits.acceptMessage('x' * 1000001), isFalse);
    });

    test('acceptEvent allows a normal event', () {
      expect(IngressLimits.acceptEvent(_event()), isTrue);
    });

    test('acceptEvent rejects oversized note bodies', () {
      expect(
        IngressLimits.acceptEvent(_event(content: 'a' * 96001)),
        isFalse,
      );
      expect(
        IngressLimits.acceptEvent(_event(content: 'a' * 96000)),
        isTrue,
      );
    });

    test('acceptEvent rejects tag-count bombs', () {
      expect(IngressLimits.acceptEvent(_event(tagCount: 513)), isFalse);
      expect(IngressLimits.acceptEvent(_event(tagCount: 512)), isTrue);
    });

    test('acceptEvent rejects oversized tag values', () {
      expect(
        IngressLimits.acceptEvent(_event(tagValueLength: 2049)),
        isFalse,
      );
      expect(
        IngressLimits.acceptEvent(_event(tagValueLength: 2048)),
        isTrue,
      );
    });

    test('receipt exceptions apply only to named payload value positions', () {
      Map<String, dynamic> receipt(List<List<String>> tags,
              {int kind = 9735}) =>
          _event()
            ..['kind'] = kind
            ..['tags'] = tags;
      expect(
          IngressLimits.acceptEvent(receipt([
            ['description', 'x' * 16384]
          ])),
          isTrue);
      expect(
          IngressLimits.acceptEvent(receipt([
            ['description', 'x' * 16385]
          ])),
          isFalse);
      expect(
          IngressLimits.acceptEvent(receipt([
            ['bolt11', 'x' * 4096]
          ])),
          isTrue);
      expect(
          IngressLimits.acceptEvent(receipt([
            ['bolt11', 'x' * 4097]
          ])),
          isFalse);
      expect(
          IngressLimits.acceptEvent(receipt([
            ['other', 'x' * 2049]
          ])),
          isFalse);
      expect(
          IngressLimits.acceptEvent(receipt([
            ['description', 'x', 'x' * 2049]
          ])),
          isFalse);
      expect(
          IngressLimits.acceptEvent(receipt([
            ['description', 'x' * 2049]
          ], kind: 1)),
          isFalse);
      expect(
          IngressLimits.acceptEvent(receipt([
            ['bolt11', 'x' * 2049]
          ], kind: 1)),
          isFalse);
    });

    test('acceptEvent tolerates malformed tag shapes (verified later)', () {
      final weird = _event()..['tags'] = ['not-a-list', 42, null];
      expect(IngressLimits.acceptEvent(weird), isTrue);
    });

    test('clampLimit bounds REQ limits sent to relays', () {
      expect(IngressLimits.clampLimit(100), 100);
      expect(IngressLimits.clampLimit(10000), IngressLimits.maxQueryLimit);
      expect(IngressLimits.clampLimit(0), 1);
      expect(IngressLimits.clampLimit(-50), 1);
      expect(IngressLimits.clampLimit(null), 100);
      expect(IngressLimits.clampLimit('250'), 250);
      expect(IngressLimits.clampLimit('not-a-number'), 100);
    });
  });
}
