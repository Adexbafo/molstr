import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'nostr_event.dart';

class NotePowException implements Exception {
  const NotePowException(this.message);

  final String message;
}

typedef MinedNote = ({
  String id,
  int createdAt,
  List<List<String>> tags,
});

typedef _Work = ({
  String pubkey,
  int createdAt,
  String content,
  List<List<String>> tags,
  int bits,
});

final _hexId = RegExp(r'^[0-9a-f]{64}$');

int leadingZeroBits(String id) {
  if (id.length != 64 || !_hexId.hasMatch(id)) {
    throw const FormatException('Expected a lowercase hexadecimal event ID.');
  }

  var bits = 0;
  for (var i = 0; i < id.length; i++) {
    final nibble = int.parse(id[i], radix: 16);
    if (nibble == 0) {
      bits += 4;
    } else {
      return bits +
          (nibble < 2
              ? 3
              : nibble < 4
                  ? 2
                  : nibble < 8
                      ? 1
                      : 0);
    }
  }
  return bits;
}

/// Returns the committed difficulty from a NIP-13 nonce tag, or null.
int? powDifficultyFromTags(List<List<String>> tags) {
  for (final tag in tags) {
    if (tag.length >= 3 && tag[0] == 'nonce') {
      final bits = int.tryParse(tag[2]);
      if (bits != null && bits > 0) return bits;
    }
  }
  return null;
}

/// The highest difficulty the composer ladder offers.
const maxPowBits = 24;

Future<MinedNote> mineTextNote({
  required String pubkey,
  required int createdAt,
  required String content,
  required List<List<String>> tags,
  required int bits,
}) {
  if (bits < 1 || bits > maxPowBits) {
    throw const NotePowException('Choose a difficulty between 1 and 24 bits.');
  }

  return compute(
    _mine,
    (
      pubkey: pubkey,
      createdAt: createdAt,
      content: content,
      tags: tags,
      bits: bits,
    ),
  );
}

MinedNote _mine(_Work work) {
  final nonceTag = <String>['nonce', '0', '${work.bits}'];
  final tags = <List<String>>[
    for (final tag in work.tags)
      if (tag.isEmpty || tag.first != 'nonce') List<String>.of(tag),
    nonceTag,
  ];

  // Serialize the event exactly once and locate the nonce inside the
  // serialized JSON. Every attempt then only splices the new nonce into the
  // byte buffer and re-hashes — no jsonEncode per attempt, which makes the
  // upper half of the difficulty ladder (16/20/24) practical on phones.
  final serialized = jsonEncode([
    0,
    work.pubkey,
    work.createdAt,
    1,
    tags,
    work.content,
  ]);
  const marker = '"nonce","';
  final markerIdx = serialized.lastIndexOf(marker);
  final closeQuote =
      markerIdx < 0 ? -1 : serialized.indexOf('"', markerIdx + marker.length);

  final Stopwatch stopwatch = Stopwatch()..start();
  if (markerIdx >= 0 && closeQuote > markerIdx) {
    final prefix =
        utf8.encode(serialized.substring(0, markerIdx + marker.length));
    final suffix = utf8.encode(serialized.substring(closeQuote));
    final buffer = Uint8List(prefix.length + 20 + suffix.length);
    buffer.setRange(0, prefix.length, prefix);

    for (var nonce = 0;; nonce++) {
      if (stopwatch.elapsed >
          Duration(
              minutes: work.bits >= 24
                  ? 30
                  : work.bits >= 20
                      ? 10
                      : 2)) {
        throw const NotePowException(
            'Proof of work timed out. Nothing was sent; try a lower difficulty.');
      }
      final digits = utf8.encode('$nonce');
      buffer.setRange(prefix.length, prefix.length + digits.length, digits);
      buffer.setRange(prefix.length + digits.length,
          prefix.length + digits.length + suffix.length, suffix);
      final id = sha256
          .convert(
              buffer.sublist(0, prefix.length + digits.length + suffix.length))
          .toString();
      if (leadingZeroBits(id) >= work.bits) {
        nonceTag[1] = '$nonce';
        // Fail-safe: the spliced bytes must hash identically to the regular
        // serialization path, otherwise never publish.
        final canonical = NostrEvent.computeId(
          pubkey: work.pubkey,
          createdAt: work.createdAt,
          kind: 1,
          tags: tags,
          content: work.content,
        );
        if (canonical != id) {
          throw const NotePowException(
              'Mined proof of work did not match the event. Nothing was sent.');
        }
        return (id: id, createdAt: work.createdAt, tags: tags);
      }
    }
  }

  // Fallback: canonical path (should not normally be reached).
  for (var nonce = 0;; nonce++) {
    if (stopwatch.elapsed >
        Duration(
            minutes: work.bits >= 24
                ? 30
                : work.bits >= 20
                    ? 10
                    : 2)) {
      throw const NotePowException(
          'Proof of work timed out. Nothing was sent; try a lower difficulty.');
    }
    nonceTag[1] = '$nonce';
    final id = NostrEvent.computeId(
      pubkey: work.pubkey,
      createdAt: work.createdAt,
      kind: 1,
      tags: tags,
      content: work.content,
    );
    if (leadingZeroBits(id) >= work.bits) {
      return (id: id, createdAt: work.createdAt, tags: tags);
    }
  }
}
