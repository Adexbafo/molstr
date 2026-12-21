import 'dart:async';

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
  static Future<void>? _mutationTail;

  // Invalidate synchronously, including queued writers. Never let one explicit
  // URI/mode operation interleave with a later operation from another instance.
  Future<T> _mutate<T>(Future<T> Function() mutation) {
    final previous = _mutationTail;
    final done = Completer<void>();
    _mutationTail = done.future;
    return _credentialFence.mutate(() async {
      try {
        if (previous != null) await previous;
        return await mutation();
      } finally {
        if (identical(_mutationTail, done.future)) _mutationTail = null;
        done.complete(); // A failed write must not poison the queue.
      }
    });
  }

  Future<bool> _reviewedMutation({
    required int expectedGeneration,
    required bool Function() isContextCurrent,
    required Future<void> Function() mutation,
  }) {
    if (isMutatingCredentials ||
        mutationGeneration != expectedGeneration ||
        !isContextCurrent()) {
      return Future<bool>.value(false);
    }
    return _mutate(() async {
      // Our own fence entry accounts for exactly one increment. Another writer
      // or a lost UI context before this first write invalidates the approval.
      if (mutationGeneration != expectedGeneration + 1 || !isContextCurrent()) {
        return false;
      }
      await mutation();
      return true;
    });
  }

  /// Commit an explicitly reviewed connection and mode as one serialized
  /// operation. False means no writes began. Once admitted, storage writes may
  /// complete despite a later context change; errors may leave partial state.
  /// This is not an OS transaction or rollback mechanism.
  Future<bool> saveReviewed(
    String pubkey,
    String uri,
    NwcEncryption mode, {
    required int expectedGeneration,
    required bool Function() isContextCurrent,
  }) =>
      _reviewedMutation(
        expectedGeneration: expectedGeneration,
        isContextCurrent: isContextCurrent,
        mutation: () async {
          NwcConnection.parse(uri);
          await _secret.write(pubkey, uri.trim());
          await _secret.writeMode(pubkey, mode.storageValue);
        },
      );

  Future<bool> clearReviewed(
    String pubkey, {
    required int expectedGeneration,
    required bool Function() isContextCurrent,
  }) =>
      _reviewedMutation(
        expectedGeneration: expectedGeneration,
        isContextCurrent: isContextCurrent,
        mutation: () async {
          await _secret.delete(pubkey);
          await _secret.deleteMode(pubkey);
        },
      );

  Future<bool> saveEncryptionReviewed(
    String pubkey,
    NwcEncryption mode, {
    required int expectedGeneration,
    required bool Function() isContextCurrent,
  }) =>
      _reviewedMutation(
        expectedGeneration: expectedGeneration,
        isContextCurrent: isContextCurrent,
        mutation: () => _secret.writeMode(pubkey, mode.storageValue),
      );
  int get mutationGeneration => _credentialFence.generation;
  bool get isMutatingCredentials => _credentialFence.isMutating;
  NwcStore({NwcSecretStorage? secretStorage})
      : _secret = secretStorage ?? SecureNwcStorage();

  final NwcSecretStorage _secret;

  Future<void> save(String pubkey, String uri) => _mutate(() async {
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

  Future<void> clear(String pubkey) => _mutate(() async {
        await _secret.delete(pubkey);
        await _secret.deleteMode(pubkey);
      });

  Future<NwcEncryption> loadEncryption(String pubkey) async {
    final v = await _secret.readMode(pubkey);
    return NwcEncryption.fromStorage(v);
  }

  Future<void> saveEncryption(String pubkey, NwcEncryption mode) =>
      _mutate(() => _secret.writeMode(pubkey, mode.storageValue));
}
