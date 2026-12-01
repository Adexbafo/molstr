import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';

NostrEvent _event(List<List<String>> tags) {
  return NostrEvent.sign(
    privateKeyHex: 'd' * 64,
    kind: 1,
    content: 'body',
    tags: tags,
  );
}

void main() {
  group('NIP-36 content warnings (Group E4)', () {
    test('no content-warning tag yields null', () {
      expect(_event(const []).contentWarning, isNull);
    });

    test('tag with reason returns the reason', () {
      expect(
        _event(const [
          ['content-warning', 'violence'],
        ]).contentWarning,
        'violence',
      );
    });

    test('tag without reason returns empty string, not null', () {
      expect(
        _event(const [
          ['content-warning'],
        ]).contentWarning,
        '',
      );
    });

    test('first content-warning tag wins', () {
      expect(
        _event(const [
          ['content-warning', 'first'],
          ['content-warning', 'second'],
        ]).contentWarning,
        'first',
      );
    });

    test('unrelated tags are ignored', () {
      expect(
        _event(const [
          ['t', 'nostr-game'],
          ['cw-lookalike', 'nope'],
        ]).contentWarning,
        isNull,
      );
    });
  });
}
