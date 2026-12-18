import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';

void main() {
  test(
      'naddr encodes UTF-8 identifier, author and big-endian kind without relays',
      () {
    const identifier = 'relay guide 🔒';
    final encoded = Nip19.naddrFromCoordinate(
        pubkeyHex: '12' * 32, kind: 30023, identifier: identifier);
    final decoded = Nip19.decode(encoded);
    expect(decoded.hrp, 'naddr');
    final d = utf8.encode(identifier);
    expect(Nip19.convertBits(data: decoded.words, from: 5, to: 8, pad: false), [
      0,
      d.length,
      ...d,
      2,
      32,
      ...List.filled(32, 0x12),
      3,
      4,
      0,
      0,
      0x75,
      0x47
    ]);
    expect(
        Nip19.naddrFromCoordinate(
            pubkeyHex: '12' * 32, kind: 30023, identifier: ''),
        startsWith('naddr1'));
  });
  test(
      'naddr rejects invalid coordinates and counts UTF-8 bytes, not characters',
      () {
    for (final kind in [-1, 0x100000000]) {
      expect(
          () => Nip19.naddrFromCoordinate(
              pubkeyHex: '12' * 32, kind: kind, identifier: ''),
          throwsFormatException);
    }
    expect(
        () => Nip19.naddrFromCoordinate(
            pubkeyHex: '12', kind: 30023, identifier: ''),
        throwsFormatException);
    expect(
        () => Nip19.naddrFromCoordinate(
            pubkeyHex: 'zz' * 32, kind: 30023, identifier: ''),
        throwsFormatException);
    expect(
        () => Nip19.naddrFromCoordinate(
            pubkeyHex: '12' * 32, kind: 30023, identifier: 'é' * 128),
        throwsFormatException);
    expect(
        Nip19.naddrFromCoordinate(
            pubkeyHex: '12' * 32, kind: 30023, identifier: 'x' * 255),
        startsWith('naddr1'));
  });
  test('nsec round trip works', () {
    final hex = List.filled(32, '11').join();
    final nsec = Nip19.nsecFromHex(hex);

    expect(nsec.startsWith('nsec1'), isTrue);
    expect(Nip19.hexFromNsec(nsec), hex);
  });

  test('npub round trip works', () {
    final hex = List.filled(32, '22').join();
    final npub = Nip19.npubFromHex(hex);

    expect(npub.startsWith('npub1'), isTrue);
    expect(Nip19.hexFromNpub(npub), hex);
  });

  test('rejects an nsec used as an npub', () {
    final nsec = Nip19.nsecFromHex(List.filled(32, '33').join());

    expect(
      () => Nip19.hexFromNpub(nsec),
      throwsA(isA<FormatException>()),
    );
  });

  test('generated identity has valid key formats', () {
    final generated = IdentityService().generateIdentity();

    expect(generated.nsec.startsWith('nsec1'), isTrue);
    expect(generated.identity.npub.startsWith('npub1'), isTrue);
    expect(generated.identity.pubkey.length, 64);
  });

  test('matches official NIP-19 npub specification vector', () {
    const pubkeyHex =
        '3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d';
    const expectedNpub =
        'npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6';

    expect(Nip19.npubFromHex(pubkeyHex), expectedNpub);
    expect(Nip19.hexFromNpub(expectedNpub), pubkeyHex);
  });
}
