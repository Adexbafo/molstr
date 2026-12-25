import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/nwc_cipher.dart';
import 'package:molstr/core/payments/nwc_store.dart';

// Disposable local storage only. No wallet, relay, network or crypto bypass.
class _Secrets implements NwcSecretStorage {
  final uris = <String, String>{};
  final modes = <String, String>{};
  final mutations = <String>[];
  Completer<void>? readStarted;
  Completer<void>? releaseRead;
  Object? readFailure;

  @override
  Future<String?> read(String pubkey) async {
    if (readFailure != null) throw readFailure!;
    final snapshot = uris[pubkey.toLowerCase()];
    final held = releaseRead;
    if (held != null) {
      releaseRead = null;
      readStarted!.complete();
      await held.future;
    }
    return snapshot;
  }

  @override
  Future<void> write(String pubkey, String value) async {
    mutations.add('write-uri');
    uris[pubkey.toLowerCase()] = value;
  }

  @override
  Future<void> delete(String pubkey) async {
    mutations.add('delete-uri');
    uris.remove(pubkey.toLowerCase());
  }

  @override
  Future<String?> readMode(String pubkey) async => modes[pubkey.toLowerCase()];

  @override
  Future<void> writeMode(String pubkey, String value) async {
    mutations.add('write-mode');
    modes[pubkey.toLowerCase()] = value;
  }

  @override
  Future<void> deleteMode(String pubkey) async {
    mutations.add('delete-mode');
    modes.remove(pubkey.toLowerCase());
  }
}

void main() {
  final alice = 'a' * 64;
  final bob = 'd' * 64;
  final wallet = 'b' * 64;
  final secret = 'c' * 64;
  final uri = 'nostr+walletconnect://$wallet'
      '?relay=wss%3A%2F%2Fwallet.example&secret=$secret';
  final invalid = <String, String>{
    'unrecognized text': 'not a wallet connection',
    'wrong scheme': 'https://$wallet?relay=wss://wallet.example&secret=$secret',
    'invalid wallet key':
        'nostr+walletconnect://invalid?relay=wss://wallet.example&secret=$secret',
    'missing secret':
        'nostr+walletconnect://$wallet?relay=wss://wallet.example',
    'invalid secret':
        'nostr+walletconnect://$wallet?relay=wss://wallet.example&secret=invalid',
    'duplicate secret': '$uri&secret=$secret',
    'missing relay': 'nostr+walletconnect://$wallet?secret=$secret',
    'insecure relay':
        'nostr+walletconnect://$wallet?relay=ws://wallet.example&secret=$secret',
    'relay userinfo':
        'nostr+walletconnect://$wallet?relay=wss://user@wallet.example&secret=$secret',
  };

  for (final sample in invalid.entries) {
    test('reading ${sample.key} fails closed without deleting credentials',
        () async {
      final storage = _Secrets()
        ..uris[alice] = sample.value
        ..uris[bob] = uri
        ..modes[alice] = 'nip04'
        ..modes[bob] = 'nip44_v2';
      final beforeUris = Map<String, String>.from(storage.uris);
      final beforeModes = Map<String, String>.from(storage.modes);
      final store = NwcStore(secretStorage: storage);
      final generation = store.mutationGeneration;

      expect(await store.load(alice), isNull);
      expect(await store.isConnected(alice), isFalse);
      expect(await store.load(alice),
          isNull); // Repeated reads never repair/reset.
      expect(storage.uris, beforeUris);
      expect(storage.modes, beforeModes);
      expect(storage.mutations, isEmpty);
      expect(store.mutationGeneration, generation);
      expect(store.isMutatingCredentials, isFalse);
      expect(await store.isConnected(bob), isTrue);
    });
  }

  for (final absent in [null, '']) {
    test(
        'reading ${absent == null ? 'missing' : 'empty'} configuration is non-destructive',
        () async {
      final storage = _Secrets()..modes[alice] = 'nip04';
      if (absent != null) storage.uris[alice] = absent;
      final before = Map<String, String>.from(storage.uris);
      final store = NwcStore(secretStorage: storage);
      final generation = store.mutationGeneration;
      expect(await store.load(alice), isNull);
      expect(await store.isConnected(alice), isFalse);
      expect(storage.uris, before);
      expect(storage.modes[alice], 'nip04');
      expect(storage.mutations, isEmpty);
      expect(store.mutationGeneration, generation);
    });
  }

  test(
      'parseable credential and encryption reads do not mutate or imply a live connection',
      () async {
    final storage = _Secrets()
      ..uris[alice] = uri
      ..modes[alice] = 'nip04';
    final store = NwcStore(secretStorage: storage);
    final generation = store.mutationGeneration;
    final connection = await store.load(alice.toUpperCase());
    expect(connection!.walletPubkey, wallet);
    expect(connection.secret, secret);
    expect(connection.relays, ['wss://wallet.example']);
    expect(await store.isConnected(alice), isTrue);
    expect(await store.loadEncryption(alice), NwcEncryption.nip04);
    expect(storage.uris[alice], uri);
    expect(storage.modes[alice], 'nip04');
    expect(storage.mutations, isEmpty);
    expect(store.mutationGeneration, generation);
  });

  for (final predicate in [false, true]) {
    test(
        '${predicate ? 'isConnected' : 'load'} propagates storage failure without mutation',
        () async {
      final failure = StateError('Disposable storage unavailable');
      final storage = _Secrets()
        ..uris[alice] = uri
        ..modes[alice] = 'nip04'
        ..readFailure = failure;
      final store = NwcStore(secretStorage: storage);
      final generation = store.mutationGeneration;
      final operation =
          predicate ? store.isConnected(alice) : store.load(alice);
      await expectLater(operation, throwsA(same(failure)));
      expect(storage.uris[alice], uri);
      expect(storage.modes[alice], 'nip04');
      expect(storage.mutations, isEmpty);
      expect(store.mutationGeneration, generation);
    });

    test(
        'stale malformed ${predicate ? 'isConnected' : 'load'} cannot delete a newly saved connection',
        () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final storage = _Secrets()
        ..uris[alice] = 'malformed disposable credential'
        ..modes[alice] = 'nip44_v2'
        ..uris[bob] = uri
        ..readStarted = started
        ..releaseRead = release;
      final reader = NwcStore(secretStorage: storage);
      final writer = NwcStore(secretStorage: storage);
      final pending =
          predicate ? reader.isConnected(alice) : reader.load(alice);
      await started.future;
      await writer.save(alice, uri);
      await writer.saveEncryption(alice, NwcEncryption.nip04);
      final generationAfterSave = writer.mutationGeneration;
      release.complete();
      if (predicate) {
        expect(
            await pending, isFalse); // The read saw the old malformed snapshot.
      } else {
        expect(await pending, isNull);
      }
      expect(storage.uris[alice], uri);
      expect(storage.modes[alice], 'nip04');
      expect(storage.uris[bob], uri);
      expect(storage.mutations, ['write-uri', 'write-mode']);
      expect(reader.mutationGeneration, generationAfterSave);
      expect(await reader.isConnected(alice), isTrue);
    });
  }

  test('stale malformed read does not repeat or undo an explicit disconnect',
      () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final storage = _Secrets()
      ..uris[alice] = 'malformed disposable credential'
      ..modes[alice] = 'nip04'
      ..uris[bob] = uri
      ..readStarted = started
      ..releaseRead = release;
    final reader = NwcStore(secretStorage: storage);
    final pending = reader.load(alice);
    await started.future;
    final writer = NwcStore(secretStorage: storage);
    await writer.clear(alice);
    final generationAfterClear = writer.mutationGeneration;
    release.complete();
    expect(await pending, isNull);
    expect(storage.uris.containsKey(alice), isFalse);
    expect(storage.modes.containsKey(alice), isFalse);
    expect(storage.uris[bob], uri);
    expect(storage.mutations, ['delete-uri', 'delete-mode']);
    expect(reader.mutationGeneration, generationAfterClear);
  });

  test('explicit save and clear remain available for a malformed configuration',
      () async {
    final storage = _Secrets()
      ..uris[alice] = 'malformed disposable credential'
      ..modes[alice] = 'nip04'
      ..uris[bob] = uri;
    final store = NwcStore(secretStorage: storage);
    await store.save(alice, uri);
    expect(await store.isConnected(alice), isTrue);
    await store.clear(alice);
    expect(await store.isConnected(alice), isFalse);
    expect(storage.uris.containsKey(alice), isFalse);
    expect(storage.modes.containsKey(alice), isFalse);
    expect(storage.uris[bob], uri);
    expect(storage.mutations, ['write-uri', 'delete-uri', 'delete-mode']);
  });

  test('invalid explicit save cannot overwrite the existing credential or mode',
      () async {
    final storage = _Secrets()
      ..uris[alice] = uri
      ..modes[alice] = 'nip04';
    final store = NwcStore(secretStorage: storage);
    await expectLater(store.save(alice, 'malformed disposable credential'),
        throwsFormatException);
    expect(storage.uris[alice], uri);
    expect(storage.modes[alice], 'nip04');
    expect(storage.mutations, isEmpty);
    expect(store.isMutatingCredentials, isFalse);
  });
}
