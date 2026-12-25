import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';

// Synthetic credentials and storage only. No platform keyring/journal/network.
class RestoreMemoryStorage extends FlutterSecureStorage {
  final data = <String, String>{};
  final reads = <String>[];
  final writes = <String>[];
  final deletes = <String>[];
  int? failWrite;
  bool failRead = false;
  bool sideEffectBeforeFailure = false;
  Future<void> Function(int)? afterWrite;

  @override
  Future<String?> read(
      {required String key,
      AppleOptions? iOptions,
      AndroidOptions? aOptions,
      LinuxOptions? lOptions,
      WebOptions? webOptions,
      AppleOptions? mOptions,
      WindowsOptions? wOptions}) async {
    reads.add(key);
    if (failRead) throw StateError('synthetic storage failure');
    return data[key];
  }

  @override
  Future<void> write(
      {required String key,
      required String? value,
      AppleOptions? iOptions,
      AndroidOptions? aOptions,
      LinuxOptions? lOptions,
      WebOptions? webOptions,
      AppleOptions? mOptions,
      WindowsOptions? wOptions}) async {
    writes.add(key);
    final fail = writes.length == failWrite;
    if (fail && !sideEffectBeforeFailure) {
      throw StateError('synthetic write failure');
    }
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
    await afterWrite?.call(writes.length);
    if (fail) throw StateError('synthetic post-side-effect failure');
  }

  @override
  Future<void> delete(
      {required String key,
      AppleOptions? iOptions,
      AndroidOptions? aOptions,
      LinuxOptions? lOptions,
      WebOptions? webOptions,
      AppleOptions? mOptions,
      WindowsOptions? wOptions}) async {
    deletes.add(key);
    data.remove(key);
  }
}

Matcher restoreCode(String code) => isA<LocalIdentityRestoreException>()
    .having((e) => e.code, 'non-secret reason', code);

void main() {
  final nsec = Nip19.nsecFromHex('11' * 32);
  final other = Nip19.nsecFromHex('22' * 32);
  bool current() => true;
  late RestoreMemoryStorage storage;
  late IdentityService service;
  setUp(() {
    storage = RestoreMemoryStorage();
    service = IdentityService(storage: storage);
    storage.data['molstr.zap.nwc_attempt_journal.continuity.v3'] =
        'synthetic-preserve';
    storage.data['unrelated-wallet-record'] = 'synthetic-wallet-preserve';
  });

  test(
      'review is read-only; explicit import writes exactly four identity fields',
      () async {
    final before = Map.of(storage.data);
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    expect(storage.data, before);
    expect(storage.writes, isEmpty);
    expect(storage.deletes, isEmpty);
    expect(review.identity.type, IdentityType.localKey);
    expect(review.identity.npub, startsWith('npub1'));
    final pub = review.identity.pubkey;
    final identity = await service.restoreLocalIdentityReviewed(nsec,
        review: review, isContextCurrent: current);
    expect(identity.pubkey, pub);
    expect(storage.writes, [
      'molstr.nsec.$pub',
      'molstr.identity.type.$pub',
      'molstr.accounts.list',
      'molstr.active.pubkey'
    ]);
    expect(storage.data['molstr.accounts.list'], jsonEncode([pub]));
    expect(storage.data['molstr.active.pubkey'], pub);
    expect(storage.deletes, isEmpty);
    for (final entry in before.entries) {
      expect(storage.data[entry.key], entry.value);
    }
    expect(storage.reads.any((k) => k.contains('nwc') || k.contains('wallet')),
        isFalse);
  });

  final destinations = <String, Map<String, String>>{
    'local': {'molstr.accounts.list': '["${'a' * 64}"]'},
    'amber': {
      'molstr.accounts.list': '["${'b' * 64}"]',
      'molstr.identity.type.${'b' * 64}': 'amber'
    },
    'bunker': {
      'molstr.accounts.list': '["${'c' * 64}"]',
      'molstr.identity.type.${'c' * 64}': 'bunker'
    },
    'legacy': {'molstr.identity.nsec': nsec},
    'empty legacy marker': {'molstr.identity.nsec': ''},
    'active-only': {'molstr.active.pubkey': 'a' * 64},
    'empty active marker': {'molstr.active.pubkey': ''},
    'malformed registry': {'molstr.accounts.list': 'not-json'},
    'empty registry string': {'molstr.accounts.list': ''},
    'null JSON': {'molstr.accounts.list': 'null'},
    'wrong JSON type': {'molstr.accounts.list': '{}'},
  };
  for (final entry in destinations.entries) {
    test('rejects ${entry.key} destination without legacy migration or writes',
        () async {
      storage.data.addAll(entry.value);
      final before = Map.of(storage.data);
      await expectLater(
          service.reviewLocalIdentityRestore(nsec, isContextCurrent: current),
          throwsA(restoreCode('destination-not-empty')));
      expect(storage.data, before);
      expect(storage.writes, isEmpty);
      expect(storage.deletes, isEmpty);
    });
  }

  for (final prefix in [
    'molstr.nsec.',
    'molstr.identity.type.',
    'molstr.amber.package.',
    'molstr.bunker.',
    'molstr.bunker.session.'
  ]) {
    test('rejects orphaned $prefix marker including empty values', () async {
      final pub = service.identityFromNsec(nsec).pubkey;
      storage.data['$prefix$pub'] = '';
      await expectLater(
          service.reviewLocalIdentityRestore(nsec, isContextCurrent: current),
          throwsA(restoreCode('destination-not-empty')));
      expect(storage.writes, isEmpty);
      expect(storage.deletes, isEmpty);
    });
  }

  test(
      'explicit empty JSON list is supported, not confused with malformed data',
      () async {
    storage.data['molstr.accounts.list'] = '[]';
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    await service.restoreLocalIdentityReviewed(nsec,
        review: review, isContextCurrent: current);
    expect(storage.writes.length, 4);
  });

  test('changed empty snapshot invalidates review before first write',
      () async {
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    storage.data['molstr.accounts.list'] = '[]';
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('context-changed')));
    expect(storage.writes, isEmpty);
  });

  test('new destination conflict after review is not overwritten', () async {
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    storage.data['molstr.active.pubkey'] = 'a' * 64;
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('destination-not-empty')));
    expect(storage.writes, isEmpty);
  });

  test(
      'lost context, another recovered key and another service cannot reuse review',
      () async {
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: () => false),
        throwsA(restoreCode('context-changed')));
    await expectLater(
        service.restoreLocalIdentityReviewed(other,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('context-changed')));
    await expectLater(
        IdentityService(storage: storage).restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('context-changed')));
    expect(storage.writes, isEmpty);
  });

  test('credential generation changes invalidate review', () async {
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    await service.switchAccount('a' * 64);
    storage.writes.clear();
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('context-changed')));
    expect(storage.writes, isEmpty);
  });

  test(
      'admitted restore excludes concurrent credential mutations and duplicate approval',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    storage.afterWrite = (i) async {
      if (i == 1) {
        entered.complete();
        await release.future;
      }
    };
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    final pending = service.restoreLocalIdentityReviewed(nsec,
        review: review, isContextCurrent: current);
    await entered.future;
    expect(() => IdentityService(storage: storage).switchAccount('b' * 64),
        throwsA(restoreCode('restore-busy')));
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('context-changed')));
    release.complete();
    await pending;
    expect(storage.writes.length, 4);
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('context-changed')));
  });

  for (var failure = 1; failure <= 4; failure++) {
    test(
        'failure at admitted write $failure stops without deletion, rollback or same-service retry',
        () async {
      storage.failWrite = failure;
      final review = await service.reviewLocalIdentityRestore(nsec,
          isContextCurrent: current);
      await expectLater(
          service.restoreLocalIdentityReviewed(nsec,
              review: review, isContextCurrent: current),
          throwsA(restoreCode('partial-write')));
      expect(storage.writes.length, failure);
      expect(storage.deletes, isEmpty);
      final state = Map.of(storage.data);
      await expectLater(
          service.reviewLocalIdentityRestore(nsec, isContextCurrent: current),
          throwsA(restoreCode('context-changed')));
      expect(storage.data, state);
      expect(storage.data['molstr.zap.nwc_attempt_journal.continuity.v3'],
          'synthetic-preserve');
    });
  }

  test(
      'storage error after side effect remains partial, never a false no-write claim',
      () async {
    storage.failWrite = 1;
    storage.sideEffectBeforeFailure = true;
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: current);
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: current),
        throwsA(restoreCode('partial-write')));
    expect(storage.data['molstr.nsec.${review.identity.pubkey}'], nsec);
    expect(storage.deletes, isEmpty);
  });

  test('context loss after admitted write stops later writes without rollback',
      () async {
    var valid = true;
    final review = await service.reviewLocalIdentityRestore(nsec,
        isContextCurrent: () => valid);
    storage.afterWrite = (_) async {
      valid = false;
    };
    await expectLater(
        service.restoreLocalIdentityReviewed(nsec,
            review: review, isContextCurrent: () => valid),
        throwsA(restoreCode('partial-write')));
    expect(storage.writes.length, 1);
    expect(storage.deletes, isEmpty);
  });

  test('read failure never authorizes import or writes', () async {
    storage.failRead = true;
    await expectLater(
        service.reviewLocalIdentityRestore(nsec, isContextCurrent: current),
        throwsStateError);
    expect(storage.writes, isEmpty);
    expect(storage.deletes, isEmpty);
  });
}
