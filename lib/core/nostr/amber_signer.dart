import 'package:flutter/services.dart';

class AmberSigner {
  const AmberSigner();

  static const _channel = MethodChannel('com.rizful.molstr/identity');

  Future<({String pubkey, String packageName})> getPublicKey() async {
    final response = await _channel.invokeMapMethod<String, Object?>(
      'getPublicKey',
      {
        'permissions': [
          {'type': 'sign_event'},
          {'type': 'nip44_encrypt'},
          {'type': 'nip44_decrypt'},
        ],
      },
    );
    final pubkey = response?['result'];
    final packageName = response?['package'];
    if (pubkey is! String || packageName is! String) {
      throw StateError('Amber returned an invalid identity response.');
    }
    return (pubkey: pubkey, packageName: packageName);
  }

  Future<Map<String, Object?>> signEvent({
    required Map<String, Object?> event,
    required String currentUser,
    required String packageName,
    required String requestId,
  }) async {
    final response = await _channel.invokeMapMethod<String, Object?>(
      'signEvent',
      {
        'event': event,
        'currentUser': currentUser,
        'packageName': packageName,
        'requestId': requestId,
      },
    );
    if (response == null) {
      throw StateError('Amber returned an empty signing response.');
    }
    return response;
  }

  Future<String> encryptNip44({
    required String plaintext,
    required String recipientPubkey,
    required String currentUser,
    required String packageName,
  }) async {
    return _result(
      await _channel.invokeMapMethod<String, Object?>(
        'nip44Encrypt',
        {
          'plaintext': plaintext,
          'pubkey': recipientPubkey,
          'currentUser': currentUser,
          'packageName': packageName,
        },
      ),
    );
  }

  /// Background-only NIP-55 lookup. Null means that no remembered grant or
  /// usable provider was available; it never opens a signer approval screen.
  Future<String?> tryDecryptNip44({
    required String ciphertext,
    required String senderPubkey,
    required String currentUser,
    required String packageName,
  }) =>
      _channel.invokeMethod<String>('tryNip44Decrypt', {
        'ciphertext': ciphertext,
        'pubkey': senderPubkey,
        'currentUser': currentUser,
        'packageName': packageName,
      });

  Future<String> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
    required String currentUser,
    required String packageName,
  }) async {
    return _result(
      await _channel.invokeMapMethod<String, Object?>(
        'nip44Decrypt',
        {
          'ciphertext': ciphertext,
          'pubkey': senderPubkey,
          'currentUser': currentUser,
          'packageName': packageName,
        },
      ),
    );
  }

  String _result(Map<String, Object?>? response) {
    final result = response?['result'];
    if (result is! String) {
      throw StateError('Amber returned an empty response.');
    }
    return result;
  }
}
