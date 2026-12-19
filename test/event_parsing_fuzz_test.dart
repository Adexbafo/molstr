import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';

NostrEvent _signed({
  String content = 'hello',
  List<List<String>> tags = const [],
  int createdAt = 1700000000,
  int kind = 1,
}) {
  return NostrEvent.sign(
    privateKeyHex: 'd' * 64,
    kind: kind,
    content: content,
    tags: tags,
    createdAt: createdAt,
  );
}

void main() {
  group('event parsing fuzz (Group E2)', () {
    test('1 MB content parses and verifies without freezing', () {
      final event = _signed(content: 'a' * 1000000);
      final json = event.toJson();
      final reparsed = NostrEvent.fromJsonVerified(json);
      expect(reparsed, isNotNull);
      expect(reparsed!.content.length, 1000000);
    });

    test('5000-tag event parses (and is rejected only by signature)', () {
      final tags = [
        for (var i = 0; i < 5000; i++) ['t', 'value$i'],
      ];
      final event = _signed(tags: tags);
      // The event is signed correctly, so it verifies; the *ingress* tag cap
      // is enforced separately by IngressLimits.acceptEvent.
      expect(NostrEvent.fromJsonVerified(event.toJson()), isNotNull);
    });

    test('float created_at is rejected, not truncated', () {
      final event = _signed();
      final json = event.toJson()..['created_at'] = 1700000000.5;
      expect(NostrEvent.fromJsonVerified(json), isNull);
    });

    test('string created_at is rejected', () {
      final event = _signed();
      final json = event.toJson()..['created_at'] = '1700000000';
      expect(NostrEvent.fromJsonVerified(json), isNull);
    });

    test('bool kind is rejected', () {
      final event = _signed();
      final json = event.toJson()..['kind'] = true;
      expect(NostrEvent.fromJsonVerified(json), isNull);
    });

    test('tag containing a nested list is rejected cleanly', () {
      final event = _signed();
      final json = event.toJson()
        ..['tags'] = [
          [
            'e',
            ['nested', 'list']
          ],
        ];
      expect(NostrEvent.fromJsonVerified(json), isNull);
    });

    test('tag containing null/number is rejected cleanly', () {
      final event = _signed();
      final json = event.toJson()
        ..['tags'] = [
          ['e', null],
        ];
      expect(NostrEvent.fromJsonVerified(json), isNull);
    });

    test('null or missing fields are rejected cleanly', () {
      final event = _signed();
      for (final field in ['id', 'pubkey', 'sig', 'content', 'tags']) {
        final json = event.toJson()..remove(field);
        expect(
          NostrEvent.fromJsonVerified(json),
          isNull,
          reason: 'missing $field must yield null',
        );
      }
    });

    test('tampered content fails verification (id mismatch)', () {
      final event = _signed();
      final json = event.toJson()..['content'] = '${event.content}X';
      expect(NostrEvent.fromJsonVerified(json), isNull);
    });

    test('deeply nested JSON inside content stays a harmless string', () {
      final bomb = jsonEncode('[' * 50000 + ']' * 50000);
      final event = _signed(content: bomb);
      // The content is a string, not a parsed structure: no recursion happens.
      expect(NostrEvent.fromJsonVerified(event.toJson()), isNotNull);
    });

    test('ProfileMetadata.fromKind0 survives hostile content', () {
      final event = _signed(
        kind: 0,
        content: '{"name": "${'x' * 500000}"}',
      );
      final meta = ProfileMetadata.fromKind0(event);
      expect(meta?.name?.length, 500000);
      expect(ProfileMetadata.fromKind0(_signed(content: '{broken')), isNull);
      expect(
        ProfileMetadata.fromKind0(_signed(content: '[1,2,3]')),
        isNull,
      );
    });

    test('absurd timestamps do not crash anything', () {
      expect(NostrEvent.fromJsonVerified(_signed(createdAt: 0).toJson()),
          isNotNull);
      expect(
        NostrEvent.fromJsonVerified(
          _signed(createdAt: 999999999999).toJson(),
        ),
        isNotNull,
      );
    });
  });
}
