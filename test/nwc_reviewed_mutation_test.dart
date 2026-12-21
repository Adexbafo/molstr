import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/nwc_cipher.dart';
import 'package:molstr/core/payments/nwc_store.dart';

final _owner = 'a' * 64;
final _other = 'd' * 64;
String _uri(String key) => 'nostr+walletconnect://${key * 64}'
    '?relay=wss%3A%2F%2Fwallet.example&secret=${'c' * 64}';

class _Storage implements NwcSecretStorage {
  final uris = <String, String>{};
  final modes = <String, String>{};
  final operations = <String>[];
  Future<void> Function(String)? before;
  Future<void> _run(String operation, void Function() action) async {
    operations.add(operation);
    await before?.call(operation);
    action();
  }

  @override
  Future<String?> read(String pubkey) async => uris[pubkey];
  @override
  Future<String?> readMode(String pubkey) async => modes[pubkey];
  @override
  Future<void> write(String pubkey, String value) =>
      _run('write-uri:$pubkey', () => uris[pubkey] = value);
  @override
  Future<void> writeMode(String pubkey, String value) =>
      _run('write-mode:$pubkey', () => modes[pubkey] = value);
  @override
  Future<void> delete(String pubkey) =>
      _run('delete-uri:$pubkey', () => uris.remove(pubkey));
  @override
  Future<void> deleteMode(String pubkey) =>
      _run('delete-mode:$pubkey', () => modes.remove(pubkey));
}

void main() {
  late _Storage storage;
  late NwcStore store;
  setUp(() {
    storage = _Storage()
      ..uris[_owner] = _uri('b')
      ..modes[_owner] = 'nip44_v2'
      ..uris[_other] = _uri('e')
      ..modes[_other] = 'nip04';
    store = NwcStore(secretStorage: storage);
  });

  for (final mode in NwcEncryption.values) {
    test('reviewed save commits URI and ${mode.name} only to reviewed account',
        () async {
      final generation = store.mutationGeneration;
      expect(
          await store.saveReviewed(_owner, _uri('f'), mode,
              expectedGeneration: generation, isContextCurrent: () => true),
          isTrue);
      expect(storage.uris[_owner], _uri('f'));
      expect(storage.modes[_owner], mode.storageValue);
      expect(storage.uris[_other], _uri('e'));
      expect(storage.modes[_other], 'nip04');
      expect(storage.operations, ['write-uri:$_owner', 'write-mode:$_owner']);
      expect(store.mutationGeneration, generation + 2);
      expect(store.isMutatingCredentials, isFalse);
    });
  }

  test('reviewed disconnect clears only the bound account URI and mode',
      () async {
    final generation = store.mutationGeneration;
    expect(
        await store.clearReviewed(_owner,
            expectedGeneration: generation, isContextCurrent: () => true),
        isTrue);
    expect(storage.uris.containsKey(_owner), isFalse);
    expect(storage.modes.containsKey(_owner), isFalse);
    expect(storage.uris[_other], _uri('e'));
    expect(storage.modes[_other], 'nip04');
    expect(storage.operations, ['delete-uri:$_owner', 'delete-mode:$_owner']);
    expect(store.mutationGeneration, generation + 2);
  });

  test('reviewed encryption persistence changes only the bound account mode',
      () async {
    expect(
        await store.saveEncryptionReviewed(_owner, NwcEncryption.nip04,
            expectedGeneration: store.mutationGeneration,
            isContextCurrent: () => true),
        isTrue);
    expect(storage.uris[_owner], _uri('b'));
    expect(storage.modes[_owner], 'nip04');
    expect(storage.operations, ['write-mode:$_owner']);
  });

  for (final kind in ['save', 'clear', 'mode']) {
    test(
        'stale generation or retired context rejects reviewed $kind without writes',
        () async {
      final generation = store.mutationGeneration;
      Future<bool> attempt(int expected, bool current) => switch (kind) {
            'save' => store.saveReviewed(_owner, _uri('f'), NwcEncryption.nip04,
                expectedGeneration: expected, isContextCurrent: () => current),
            'clear' => store.clearReviewed(_owner,
                expectedGeneration: expected, isContextCurrent: () => current),
            _ => store.saveEncryptionReviewed(_owner, NwcEncryption.nip04,
                expectedGeneration: expected, isContextCurrent: () => current),
          };
      expect(await attempt(generation - 1, true), isFalse);
      expect(await attempt(generation, false), isFalse);
      expect(storage.operations, isEmpty);
      expect(storage.uris[_owner], _uri('b'));
      expect(storage.modes[_owner], 'nip44_v2');
      expect(store.mutationGeneration, generation);
    });
  }

  test('context is checked again at admission before the first storage write',
      () async {
    var checks = 0;
    final generation = store.mutationGeneration;
    expect(
        await store.clearReviewed(_owner,
            expectedGeneration: generation,
            isContextCurrent: () => ++checks == 1),
        isFalse);
    expect(checks, 2);
    expect(storage.operations, isEmpty);
    expect(storage.uris[_owner], _uri('b'));
    expect(store.mutationGeneration, generation + 2);
    expect(store.isMutatingCredentials, isFalse);
  });

  test(
      'pending writer synchronously invalidates and rejects another reviewed operation',
      () async {
    final hold = Completer<void>();
    storage.before = (_) => hold.future;
    final generation = store.mutationGeneration;
    final pending = store.save(_owner, _uri('f'));
    expect(store.isMutatingCredentials, isTrue);
    expect(store.mutationGeneration, generation + 1);
    final other = NwcStore(secretStorage: storage);
    expect(
        await other.clearReviewed(_owner,
            expectedGeneration: other.mutationGeneration,
            isContextCurrent: () => true),
        isFalse);
    hold.complete();
    await pending;
    expect(storage.uris[_owner], _uri('f'));
    expect(storage.operations, ['write-uri:$_owner']);
  });

  test('clear cannot delete the mode of a later replacement save', () async {
    final hold = Completer<void>();
    storage.before = (operation) async {
      if (operation == 'delete-uri:$_owner') await hold.future;
    };
    final clearing = store.clear(_owner);
    final other = NwcStore(secretStorage: storage);
    final saving = other.save(_owner, _uri('f'));
    final mode = other.saveEncryption(_owner, NwcEncryption.nip04);
    expect(storage.operations, ['delete-uri:$_owner']);
    expect(other.isMutatingCredentials, isTrue);
    hold.complete();
    await Future.wait([clearing, saving, mode]);
    expect(storage.operations, [
      'delete-uri:$_owner',
      'delete-mode:$_owner',
      'write-uri:$_owner',
      'write-mode:$_owner'
    ]);
    expect(storage.uris[_owner], _uri('f'));
    expect(storage.modes[_owner], 'nip04');
    expect(other.isMutatingCredentials, isFalse);
  });

  test('reviewed URI-mode pair cannot interleave a later explicit clear',
      () async {
    final hold = Completer<void>();
    storage.before = (operation) async {
      if (operation == 'write-uri:$_owner') await hold.future;
    };
    final saving = store.saveReviewed(_owner, _uri('f'), NwcEncryption.nip04,
        expectedGeneration: store.mutationGeneration,
        isContextCurrent: () => true);
    final clearing = NwcStore(secretStorage: storage).clear(_owner);
    expect(storage.operations, ['write-uri:$_owner']);
    hold.complete();
    expect(await saving, isTrue); // It was admitted before the later clear.
    await clearing;
    expect(storage.operations, [
      'write-uri:$_owner',
      'write-mode:$_owner',
      'delete-uri:$_owner',
      'delete-mode:$_owner'
    ]);
    expect(storage.uris.containsKey(_owner), isFalse);
    expect(storage.modes.containsKey(_owner), isFalse);
  });

  test('storage failure leaves no poisoned queue or automatic rollback',
      () async {
    final hold = Completer<void>();
    storage.before = (operation) async {
      if (operation == 'write-uri:$_owner') {
        await hold.future;
        throw StateError('Disposable storage failure');
      }
    };
    final saving = store.save(_owner, _uri('f'));
    final observedFailure = expectLater(saving, throwsStateError);
    final clearing = NwcStore(secretStorage: storage).clear(_owner);
    hold.complete();
    await observedFailure;
    await clearing;
    expect(storage.operations,
        ['write-uri:$_owner', 'delete-uri:$_owner', 'delete-mode:$_owner']);
    expect(store.isMutatingCredentials, isFalse);
    storage.before = null;
    await store.save(_owner, _uri('b'));
    expect(storage.uris[_owner], _uri('b'));
  });

  test(
      'paired save failure reports error and preserves partial state without resetting',
      () async {
    storage.before = (operation) async {
      if (operation == 'write-mode:$_owner') {
        throw StateError('Disposable mode failure');
      }
    };
    await expectLater(
        store.saveReviewed(_owner, _uri('f'), NwcEncryption.nip04,
            expectedGeneration: store.mutationGeneration,
            isContextCurrent: () => true),
        throwsStateError);
    expect(storage.uris[_owner], _uri('f'));
    expect(storage.modes[_owner], 'nip44_v2');
    expect(storage.operations, ['write-uri:$_owner', 'write-mode:$_owner']);
    expect(store.isMutatingCredentials, isFalse);
  });

  test(
      'invalid reviewed URI cannot overwrite credentials and releases the queue',
      () async {
    await expectLater(
        store.saveReviewed(_owner, 'invalid fixture URI', NwcEncryption.nip04,
            expectedGeneration: store.mutationGeneration,
            isContextCurrent: () => true),
        throwsFormatException);
    expect(storage.operations, isEmpty);
    expect(storage.uris[_owner], _uri('b'));
    expect(store.isMutatingCredentials, isFalse);
    await store.clear(_owner);
    expect(storage.uris.containsKey(_owner), isFalse);
  });
}
