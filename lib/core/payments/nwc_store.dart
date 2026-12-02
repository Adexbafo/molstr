import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'nwc.dart';
import 'nwc_cipher.dart';

/// Secret storage namespaced by account pubkey: every profile keeps its own
/// NWC connection. (Beta finding: account 2 saw account 1's wallet because
/// the key was global.)
abstract class NwcSecretStorage {
  Future<String?> read(String pubkey);
  Future<void> write(String pubkey, String value);
  Future<void> delete(String pubkey);
  Future<String?> readMode(String pubkey);
  Future<void> writeMode(String pubkey, String value);
  Future<void> deleteMode(String pubkey);
}

class SecureNwcStorage implements NwcSecretStorage {
  SecureNwcStorage({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _uriKey = 'molstr.nwc.uri';
  static const _encKey = 'molstr.nwc.enc';

  // Keys are namespaced per account. There is deliberately no migration from
  // the legacy global key: it is impossible to tell which account saved it,
  // and reconnecting a wallet is a one-time user action.
  static String _ns(String pubkey, String base) =>
      '$base.${pubkey.toLowerCase()}';

  @override
  Future<String?> read(String pubkey) =>
      _storage.read(key: _ns(pubkey, _uriKey));

  @override
  Future<void> write(String pubkey, String value) =>
      _storage.write(key: _ns(pubkey, _uriKey), value: value);

  @override
  Future<void> delete(String pubkey) =>
      _storage.delete(key: _ns(pubkey, _uriKey));

  @override
  Future<String?> readMode(String pubkey) =>
      _storage.read(key: _ns(pubkey, _encKey));

  @override
  Future<void> writeMode(String pubkey, String value) =>
      _storage.write(key: _ns(pubkey, _encKey), value: value);

  @override
  Future<void> deleteMode(String pubkey) =>
      _storage.delete(key: _ns(pubkey, _encKey));
}

class NwcStore {
  NwcStore({NwcSecretStorage? secretStorage})
      : _secret = secretStorage ?? SecureNwcStorage();

  final NwcSecretStorage _secret;

  Future<void> save(String pubkey, String uri) async {
    NwcConnection.parse(uri);
    await _secret.write(pubkey, uri.trim());
  }

  Future<NwcConnection?> load(String pubkey) async {
    final uri = await _secret.read(pubkey);
    if (uri == null || uri.isEmpty) return null;
    try {
      return NwcConnection.parse(uri);
    } catch (_) {
      await _secret.delete(pubkey);
      return null;
    }
  }

  Future<bool> isConnected(String pubkey) async {
    final uri = await _secret.read(pubkey);
    return uri != null && uri.isEmpty == false;
  }

  Future<void> clear(String pubkey) async {
    await _secret.delete(pubkey);
    await _secret.deleteMode(pubkey);
  }

  Future<NwcEncryption> loadEncryption(String pubkey) async {
    final v = await _secret.readMode(pubkey);
    return NwcEncryption.fromStorage(v);
  }

  Future<void> saveEncryption(String pubkey, NwcEncryption mode) =>
      _secret.writeMode(pubkey, mode.storageValue);
}
