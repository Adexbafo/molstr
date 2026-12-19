import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';

import 'http_url_policy.dart';

/// NIP-17 kind-15 metadata. Keys/nonces travel only inside the sealed rumor.
/// The uploaded object is ciphertext followed by the 16-byte GCM auth tag.
class EncryptedAttachment {
  const EncryptedAttachment(
      {required this.url,
      required this.mimeType,
      required this.keyHex,
      required this.nonceHex,
      required this.hash,
      required this.originalHash,
      required this.size});

  static const maxPlainBytes = 20 * 1024 * 1024;
  static const supportedTypes = {
    'image/jpeg',
    'image/png',
    'image/gif',
    'image/webp',
    'video/mp4',
    'video/webm',
    'video/quicktime',
  };
  final String url;
  final String mimeType;
  final String keyHex;
  final String nonceHex;
  final String hash;
  final String originalHash;
  final int size;

  List<List<String>> get tags => [
        ['file-type', mimeType],
        ['encryption-algorithm', 'aes-gcm'],
        ['decryption-key', keyHex],
        ['decryption-nonce', nonceHex],
        ['x', hash],
        if (originalHash.isNotEmpty) ['ox', originalHash],
        ['size', '$size'],
      ];

  static EncryptedAttachment? parse(String url, List<List<String>> tags) {
    const fields = {
      'file-type',
      'encryption-algorithm',
      'decryption-key',
      'decryption-nonce',
      'x',
      'ox',
      'size'
    };
    final seen = <String>{};
    for (final tag in tags) {
      if (tag.isNotEmpty &&
          fields.contains(tag.first) &&
          (tag.length != 2 || !seen.add(tag.first))) {
        return null;
      }
    }

    String? one(String name) {
      final matches = tags.where((t) => t.isNotEmpty && t[0] == name).toList();
      return matches.length == 1 && matches.single.length == 2
          ? matches.single[1]
          : null;
    }

    final normalized = tryNormalizeRemoteHttpsUrl(url, allowOnion: true);
    final mime = one('file-type');
    final key = one('decryption-key');
    final nonce = one('decryption-nonce');
    final hash = one('x');
    final original = one('ox');
    final size = int.tryParse(one('size') ?? '');
    bool hex(String? value, int length) =>
        value != null && RegExp('^[0-9a-fA-F]{$length}\$').hasMatch(value);
    if (normalized == null ||
        !supportedTypes.contains(mime) ||
        one('encryption-algorithm') != 'aes-gcm' ||
        !hex(key, 64) ||
        !hex(nonce, 24) ||
        !hex(hash, 64) ||
        (original != null && !hex(original, 64)) ||
        (seen.contains('size') && size == null) ||
        (size != null && (size < 17 || size > maxPlainBytes + 16))) {
      return null;
    }
    return EncryptedAttachment(
        url: normalized,
        mimeType: mime!,
        keyHex: key!.toLowerCase(),
        nonceHex: nonce!.toLowerCase(),
        hash: hash!.toLowerCase(),
        originalHash: original?.toLowerCase() ?? '',
        size: size ?? 0);
  }

  Future<Uint8List> decrypt(List<int> encrypted) async {
    if (encrypted.length < 17 ||
        encrypted.length > maxPlainBytes + 16 ||
        (size != 0 && size != encrypted.length) ||
        sha256.convert(encrypted).toString() != hash) {
      throw const FormatException(
          'Encrypted attachment integrity check failed.');
    }
    final box = SecretBox(encrypted.sublist(0, encrypted.length - 16),
        nonce: _unhex(nonceHex),
        mac: Mac(encrypted.sublist(encrypted.length - 16)));
    final clear = await AesGcm.with256bits()
        .decrypt(box, secretKey: SecretKey(_unhex(keyHex)));
    if (originalHash.isNotEmpty &&
        sha256.convert(clear).toString() != originalHash) {
      throw const FormatException(
          'Attachment plaintext integrity check failed.');
    }
    return Uint8List.fromList(clear);
  }
}

class PreparedAttachment {
  const PreparedAttachment(this.encrypted, this.mimeType, this.keyHex,
      this.nonceHex, this.originalHash);
  final Uint8List encrypted;
  final String mimeType;
  final String keyHex;
  final String nonceHex;
  final String originalHash;

  EncryptedAttachment atUrl(String url) {
    final descriptor = EncryptedAttachment.parse(url, [
      ['file-type', mimeType],
      ['encryption-algorithm', 'aes-gcm'],
      ['decryption-key', keyHex],
      ['decryption-nonce', nonceHex],
      ['x', sha256.convert(encrypted).toString()],
      ['ox', originalHash],
      ['size', '${encrypted.length}'],
    ]);
    if (descriptor == null) {
      throw const FormatException('Unsafe encrypted attachment URL.');
    }
    return descriptor;
  }

  static Future<PreparedAttachment> encrypt(
      List<int> clear, String mimeType) async {
    if (clear.isEmpty ||
        clear.length > EncryptedAttachment.maxPlainBytes ||
        !EncryptedAttachment.supportedTypes.contains(mimeType)) {
      throw const FormatException(
          'Choose a supported image or video of at most 20 MB.');
    }
    final aes = AesGcm.with256bits();
    final key = await aes.newSecretKey();
    final nonce = aes.newNonce();
    final box = await aes.encrypt(clear, secretKey: key, nonce: nonce);
    return PreparedAttachment(
        Uint8List.fromList([...box.cipherText, ...box.mac.bytes]),
        mimeType,
        _hex(await key.extractBytes()),
        _hex(nonce),
        sha256.convert(clear).toString());
  }
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
List<int> _unhex(String hex) => [
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16)
    ];
