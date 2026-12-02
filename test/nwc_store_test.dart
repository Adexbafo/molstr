import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/nwc_cipher.dart';
import 'package:molstr/core/payments/nwc_store.dart';

class _MemorySecretStorage implements NwcSecretStorage {
  final _values = <String, String>{};

  String _k(String pubkey, String prefix) => '$prefix.${pubkey.toLowerCase()}';

  @override
  Future<String?> read(String pubkey) async => _values[_k(pubkey, 'u')];

  @override
  Future<void> write(String pubkey, String value) async =>
      _values[_k(pubkey, 'u')] = value;

  @override
  Future<void> delete(String pubkey) async => _values.remove(_k(pubkey, 'u'));

  @override
  Future<String?> readMode(String pubkey) async => _values[_k(pubkey, 'm')];

  @override
  Future<void> writeMode(String pubkey, String value) async =>
      _values[_k(pubkey, 'm')] = value;

  @override
  Future<void> deleteMode(String pubkey) async =>
      _values.remove(_k(pubkey, 'm'));
}

void main() {
  final walletPub = bip340.getPublicKey(List.filled(32, 'aa').join());
  final secret = List.filled(32, 'bb').join();
  final testUri = 'nostr+walletconnect://$walletPub'
      '?relay=wss://relay.primal.net&secret=$secret';
  const alice = 'aaaa';
  const bob = 'bbbb';

  test('save, load round trip, then clear', () async {
    final memory = _MemorySecretStorage();
    final store = NwcStore(secretStorage: memory);
    await store.save(alice, testUri);
    expect(await store.isConnected(alice), isTrue);
    final loaded = await store.load(alice);
    expect(loaded!.walletPubkey, walletPub);
    await store.clear(alice);
    expect(await store.isConnected(alice), isFalse);
  });

  test('encryption mode persists', () async {
    final store = NwcStore(secretStorage: _MemorySecretStorage());
    expect(await store.loadEncryption(alice), NwcEncryption.nip44V2);
    await store.saveEncryption(alice, NwcEncryption.nip04);
    expect(await store.loadEncryption(alice), NwcEncryption.nip04);
  });

  test('storage is namespaced per account', () async {
    final store = NwcStore(secretStorage: _MemorySecretStorage());
    await store.save(alice, testUri);
    expect(await store.load(bob), isNull);
    expect(await store.isConnected(bob), isFalse);
    await store.clear(bob); // must not touch alice
    expect(await store.isConnected(alice), isTrue);
  });
}
