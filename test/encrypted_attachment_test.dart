// ignore_for_file: experimental_member_use
import 'dart:convert';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:cryptography/cryptography.dart';
import 'package:molstr/core/nostr/encrypted_attachment.dart';
import 'package:molstr/core/nostr/private_messages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('fresh random key/nonce per encrypted file; authenticated round trip',
      () async {
    final clear = utf8.encode('Private media, not a public upload.');
    final first = await PreparedAttachment.encrypt(clear, 'image/png');
    final second = await PreparedAttachment.encrypt(clear, 'image/png');
    expect(first.keyHex, isNot(second.keyHex));
    expect(first.nonceHex, isNot(second.nonceHex));
    expect(first.encrypted, isNot(clear));
    final descriptor = first.atUrl('https://example.com/ciphertext');
    expect(await descriptor.decrypt(first.encrypted), clear);
    expect(
        descriptor.tags
            .singleWhere((tag) => tag.first == 'encryption-algorithm')[1],
        'aes-gcm');
  });

  test('tampered bytes and key fail closed', () async {
    final prepared = await PreparedAttachment.encrypt([1, 2, 3], 'video/mp4');
    final descriptor = prepared.atUrl('https://example.com/ciphertext');
    final changed = [...prepared.encrypted]..[0] ^= 1;
    await expectLater(descriptor.decrypt(changed), throwsFormatException);
    final wrongKey = EncryptedAttachment.parse(descriptor.url, [
      for (final tag in descriptor.tags)
        if (tag.first == 'decryption-key')
          ['decryption-key', '00' * 32]
        else
          tag,
    ])!;
    await expectLater(wrongKey.decrypt(prepared.encrypted),
        throwsA(isA<SecretBoxAuthenticationError>()));
  });

  test(
      'metadata rejects unsafe URLs, active content, malformed and duplicate fields',
      () async {
    final prepared = await PreparedAttachment.encrypt([1], 'image/png');
    final good = prepared.atUrl('https://example.com/ciphertext');
    for (final url in [
      'http://example.com/a',
      'https://127.0.0.1/a',
      'file:///tmp/a',
      'javascript:alert(1)'
    ]) {
      expect(EncryptedAttachment.parse(url, good.tags), isNull);
    }
    for (final replacement in [
      ['file-type', 'image/svg+xml'],
      ['file-type', 'text/html'],
      ['decryption-key', 'bad'],
      ['decryption-nonce', '00' * 16],
      ['encryption-algorithm', 'none'],
      ['size', '-1'],
      ['size', 'not-an-integer'],
    ]) {
      expect(
          EncryptedAttachment.parse(good.url, [
            for (final tag in good.tags)
              if (tag.first == replacement.first) replacement else tag,
          ]),
          isNull);
    }
    expect(
        EncryptedAttachment.parse(good.url, [
          ...good.tags,
          ['x', good.hash]
        ]),
        isNull);
  });

  test('empty, oversize and unsupported files cannot be prepared', () async {
    await expectLater(
        PreparedAttachment.encrypt([], 'image/png'), throwsFormatException);
    await expectLater(
        PreparedAttachment.encrypt([1], 'audio/ogg'), throwsFormatException);
    await expectLater(
        PreparedAttachment.encrypt(
            List.filled(EncryptedAttachment.maxPlainBytes + 1, 0), 'video/mp4'),
        throwsFormatException);
  });

  test(
      'kind-15 attachment round-trips to recipient and self without plaintext metadata outside wraps',
      () async {
    final aliceKey = '1a' * 32;
    final bobKey = '2b' * 32;
    final alice = bip340.getPublicKey(aliceKey);
    final bob = bip340.getPublicKey(bobKey);
    final prepared =
        await PreparedAttachment.encrypt([1, 2, 3, 4], 'video/mp4');
    final attachment = prepared.atUrl('https://example.com/encrypted.bin');
    final wraps = await wrapPrivateMessage(
        senderPrivateKeyHex: aliceKey,
        senderPubkey: alice,
        recipients: [bob],
        content: attachment.url,
        attachment: attachment,
        nowSeconds: 1700000000);
    expect(wraps, hasLength(2));
    for (final wrap in wraps) {
      final encoded = jsonEncode(wrap.toJson());
      expect(encoded, isNot(contains(attachment.keyHex)));
      expect(encoded, isNot(contains(attachment.url)));
      final toBob = wrap.tags.any((tag) => tag.first == 'p' && tag[1] == bob);
      final message = await unwrapPrivateMessage(
          giftWrap: wrap,
          myPrivateKeyHex: toBob ? bobKey : aliceKey,
          myPubkey: toBob ? bob : alice);
      expect(message?.attachment?.keyHex, attachment.keyHex);
      expect(message?.attachment?.mimeType, 'video/mp4');
      expect(
          await message!.attachment!.decrypt(prepared.encrypted), [1, 2, 3, 4]);
    }
  });
}
