import '../security/context_mutation_fence.dart';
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
  static final _credentialFence = ContextMutationFence();
  int get mutationGeneration => _credentialFence.generation;
  bool get isMutatingCredentials => _credentialFence.isMutating;
  NwcStore({NwcSecretStorage? secretStorage})
      : _secret = secretStorage ?? SecureNwcStorage();

  final NwcSecretStorage _secret;

  Future<void> save(String pubkey, String uri) =>
      _credentialFence.mutate(() async {
        NwcConnection.parse(uri);
        await _secret.write(pubkey, uri.trim());
      });

  /// Read-only lookup. Invalid credentials are unusable, not silently deleted:
  /// this read may have captured an older value before an explicit save, and
  /// must never remove that newer connection or invalidate credential fences.
  Future<NwcConnection?> load(String pubkey) async {
    final uri = await _secret.read(pubkey);
    if (uri == null || uri.isEmpty) return null;
    try {
      return NwcConnection.parse(uri);
    } on FormatException {
      return null;
    }
  }

  /// Whether a locally parseable configuration exists, not a live-wallet or
  /// permission check. Like [load], never repairs or deletes stored data.
  Future<bool> isConnected(String pubkey) async => await load(pubkey) != null;

  Future<void> clear(String pubkey) => _credentialFence.mutate(() async {
        await _secret.delete(pubkey);
        await _secret.deleteMode(pubkey);
      });

  Future<NwcEncryption> loadEncryption(String pubkey) async {
    final v = await _secret.readMode(pubkey);
    return NwcEncryption.fromStorage(v);
  }

  Future<void> saveEncryption(String pubkey, NwcEncryption mode) =>
      _credentialFence
          .mutate(() => _secret.writeMode(pubkey, mode.storageValue));
}
