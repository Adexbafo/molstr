import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/bunker_session.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';

void main() {
  test('bunker connection is stored securely and removed on sign-out',
      () async {
    final secureStorage = _MemorySecureStorage();
    final secret = List.filled(64, '1').join();
    final pubkey = bip340.getPublicKey(secret);
    final connection =
        'bunker://$pubkey?relay=wss://relay.example&secret=one-time-secret';
    final session = _FakeBunkerSession(pubkey, secret);
    final identityService = IdentityService(
      storage: secureStorage,
      bunkerSessionFactory: (_, [sessionState]) async => session,
    );

    final identity = await identityService.connectBunker(connection);
    expect(identity.type, IdentityType.bunker);
    expect(
      secureStorage.data['molstr.bunker.$pubkey'],
      connection,
    );
    expect(
      secureStorage.data['molstr.bunker.session.$pubkey'],
      session.sessionState,
    );
    expect(secureStorage.data.containsKey('molstr.nsec.$pubkey'), isFalse);
    expect(await identityService.currentNsecHex(), isNull);

    final event = await identityService.signEvent(
      kind: 1,
      content: 'remote signing',
    );
    expect(event.pubkey, pubkey);
    expect(event.verify(), isTrue);

    final resumedSession = _FakeBunkerSession(pubkey, secret);
    String? resumedSessionState;
    final restartedService = IdentityService(
      storage: secureStorage,
      bunkerSessionFactory: (_, [sessionState]) async {
        resumedSessionState = sessionState;
        return resumedSession;
      },
    );
    await restartedService.signEvent(kind: 1, content: 'after restart');
    expect(resumedSessionState, session.sessionState);

    await identityService.signOut();
    expect(secureStorage.data.containsKey('molstr.bunker.$pubkey'), isFalse);
    expect(
      secureStorage.data.containsKey('molstr.bunker.session.$pubkey'),
      isFalse,
    );
    expect(await identityService.currentIdentity(), isNull);
    expect(await identityService.listIdentities(), isEmpty);
    expect(session.disposed, isTrue);
  });

  test('bunker URL validation requires a secure relay and one secret', () {
    final pubkey = List.filled(64, '2').join();

    expect(
      () => validateBunkerConnectionString(
        'bunker://$pubkey?relay=wss://relay.example&secret=secret',
      ),
      returnsNormally,
    );
    expect(
      () => validateBunkerConnectionString(
        'bunker://$pubkey?relay=ws://relay.example&secret=secret',
      ),
      throwsFormatException,
    );
    expect(
      () => validateBunkerConnectionString(
        'bunker://$pubkey?relay=wss://relay.example&secret=one&secret=two',
      ),
      throwsFormatException,
    );
  });
}

class _MemorySecureStorage extends FlutterSecureStorage {
  final data = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

class _FakeBunkerSession implements BunkerSession {
  _FakeBunkerSession(this.pubkey, this._privateKeyHex);

  @override
  final String pubkey;

  @override
  String get sessionState => 'persisted-client-session';
  final String _privateKeyHex;
  bool disposed = false;

  @override
  Future<String?> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
  }) async =>
      'decrypted';

  @override
  Future<String?> encryptNip44({
    required String plaintext,
    required String recipientPubkey,
  }) async =>
      'encrypted';

  @override
  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    required List<List<String>> tags,
    required int createdAt,
  }) async =>
      NostrEvent.sign(
        privateKeyHex: _privateKeyHex,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: createdAt,
      );

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}
