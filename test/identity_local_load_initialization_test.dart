import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';

import 'local_identity_restore_test.dart' show RestoreMemoryStorage;

class _Storage extends RestoreMemoryStorage {
  Future<void> Function(String)? afterRead;
  bool failDelete = false;
  @override
  Future<String?> read(
      {required String key,
      AppleOptions? iOptions,
      AndroidOptions? aOptions,
      LinuxOptions? lOptions,
      WebOptions? webOptions,
      AppleOptions? mOptions,
      WindowsOptions? wOptions}) async {
    final value = await super.read(key: key);
    await afterRead?.call(key);
    return value;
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
    if (failDelete) {
      throw StateError('Synthetic delete failure');
    }
    await super.delete(key: key);
  }
}

class _ChangedIdentity extends IdentityService {
  int generation = 0;
  int reads = 0;
  bool mutating = false;
  @override
  int get mutationGeneration => generation;
  @override
  bool get isMutatingCredentials => mutating;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    generation += 2;
    return null;
  }
}

void main() {
  final nsec = Nip19.nsecFromHex('11' * 32);
  final otherNsec = Nip19.nsecFromHex('22' * 32);
  bool current() => true;
  late _Storage storage;
  late IdentityService service;
  late String pubkey;
  setUp(() {
    storage = _Storage();
    service = IdentityService(storage: storage);
    pubkey = service.identityFromNsec(nsec).pubkey;
    storage.data['molstr.zap.nwc_attempt_journal.continuity.v3'] =
        'preserve-synthetic';
  });

  test(
      'modern local snapshot is stable, read-only and contains no secret fields',
      () async {
    storage.data.addAll({
      'molstr.accounts.list': jsonEncode([pubkey]),
      'molstr.active.pubkey': pubkey,
      'molstr.nsec.$pubkey': nsec
    });
    final generation = service.mutationGeneration;
    final loaded =
        await service.readLocalIdentityForLoad(isContextCurrent: current);
    expect(loaded.identity?.pubkey, pubkey);
    expect(loaded.generation, generation);
    expect(storage.writes, isEmpty);
    expect(storage.deletes, isEmpty);
  });

  test('empty identity remains empty without writes or generation change',
      () async {
    final generation = service.mutationGeneration;
    final loaded =
        await service.readLocalIdentityForLoad(isContextCurrent: current);
    expect(loaded.identity, isNull);
    expect(loaded.generation, generation);
    expect(storage.writes, isEmpty);
    expect(storage.deletes, isEmpty);
  });

  test(
      'legacy initialization yields a new snapshot but retains both fence increments',
      () async {
    storage.data['molstr.identity.nsec'] = nsec;
    final before = service.mutationGeneration;
    final loaded =
        await service.readLocalIdentityForLoad(isContextCurrent: current);
    expect(loaded.identity?.pubkey, pubkey);
    expect(loaded.generation, before + 2);
    expect(service.mutationGeneration, before + 2);
    expect(storage.writes, [
      'molstr.nsec.$pubkey',
      'molstr.accounts.list',
      'molstr.active.pubkey'
    ]);
    expect(storage.deletes, ['molstr.identity.nsec']);
    expect(storage.data['molstr.zap.nwc_attempt_journal.continuity.v3'],
        'preserve-synthetic');
  });

  test(
      'simultaneous local loads coalesce the existing conversion on one service',
      () async {
    storage.data['molstr.identity.nsec'] = nsec;
    final before = service.mutationGeneration;
    final loads = await Future.wait([
      service.readLocalIdentityForLoad(isContextCurrent: current),
      service.readLocalIdentityForLoad(isContextCurrent: current),
      service.currentIdentity(),
    ]);
    expect((loads[0] as LocalIdentityLoadSnapshot).identity?.pubkey, pubkey);
    expect((loads[1] as LocalIdentityLoadSnapshot).generation, before + 2);
    expect((loads[2] as Identity).pubkey, pubkey);
    expect(storage.writes.length, 3);
    expect(storage.deletes.length, 1);
  });

  test('a new local load can join the recognized in-flight initialization',
      () async {
    storage.data['molstr.identity.nsec'] = nsec;
    final entered = Completer<void>();
    final release = Completer<void>();
    storage.afterWrite = (i) async {
      if (i == 1) {
        entered.complete();
        await release.future;
      }
    };
    final first = service.readLocalIdentityForLoad(isContextCurrent: current);
    await entered.future;
    expect(service.isMutatingCredentials, isTrue);
    final second = service.readLocalIdentityForLoad(isContextCurrent: current);
    release.complete();
    final result = await Future.wait([first, second]);
    expect(result.map((x) => x.identity?.pubkey), [pubkey, pubkey]);
    expect(result[0].generation, result[1].generation);
    expect(storage.writes.length, 3);
  });

  test('stale UI context before initialization performs no storage reads',
      () async {
    await expectLater(
        service.readLocalIdentityForLoad(isContextCurrent: () => false),
        throwsStateError);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
  });

  test('retired UI context never receives a usable snapshot after conversion',
      () async {
    var valid = true;
    storage.data['molstr.identity.nsec'] = nsec;
    storage.afterRead = (key) async {
      if (key == 'molstr.identity.nsec') valid = false;
    };
    await expectLater(
        service.readLocalIdentityForLoad(isContextCurrent: () => valid),
        throwsStateError);
    // Internal conversion can already have completed; no rollback is promised.
    expect(storage.data['molstr.active.pubkey'], pubkey);
  });

  test(
      'account switch during the pre-write read cannot be rebased or overwritten',
      () async {
    storage.data['molstr.identity.nsec'] = nsec;
    var switched = false;
    final other = service.identityFromNsec(otherNsec).pubkey;
    storage.afterRead = (key) async {
      if (key == 'molstr.identity.nsec' && !switched) {
        switched = true;
        await service.switchAccount(other);
      }
    };
    await expectLater(
        service.readLocalIdentityForLoad(isContextCurrent: current),
        throwsStateError);
    expect(storage.data['molstr.active.pubkey'], other);
    expect(storage.writes, ['molstr.active.pubkey']);
    expect(storage.data['molstr.identity.nsec'], nsec);
    expect(storage.deletes, isEmpty);
  });

  test(
      'account switch during an admitted conversion stops its remaining writes',
      () async {
    storage.data['molstr.identity.nsec'] = nsec;
    final other = service.identityFromNsec(otherNsec).pubkey;
    storage.afterWrite = (i) async {
      if (i == 1) await service.switchAccount(other);
    };
    await expectLater(
        service.readLocalIdentityForLoad(isContextCurrent: current),
        throwsStateError);
    expect(storage.data['molstr.active.pubkey'], other);
    expect(storage.data.containsKey('molstr.accounts.list'), isFalse);
    expect(storage.deletes, isEmpty);
  });

  for (var i = 1; i <= 3; i++) {
    test(
        'conversion write failure $i never issues a successful initialization snapshot',
        () async {
      storage.data['molstr.identity.nsec'] = nsec;
      storage.failWrite = i;
      await expectLater(
          service.readLocalIdentityForLoad(isContextCurrent: current),
          throwsStateError);
      expect(storage.writes.length, i);
      expect(storage.deletes, isEmpty);
      expect(storage.data['molstr.zap.nwc_attempt_journal.continuity.v3'],
          'preserve-synthetic');
    });
  }

  test(
      'exact two generation increments after a failed deletion are not success proof',
      () async {
    storage.data['molstr.identity.nsec'] = nsec;
    storage.failDelete = true;
    final before = service.mutationGeneration;
    await expectLater(
        service.readLocalIdentityForLoad(isContextCurrent: current),
        throwsStateError);
    expect(service.mutationGeneration, before + 2);
    expect(storage.data['molstr.identity.nsec'], nsec);
    expect(storage.data['molstr.active.pubkey'], pubkey);
  });

  test(
      'an arbitrary generation-plus-two identity read cannot impersonate initialization',
      () async {
    final changed = _ChangedIdentity();
    await expectLater(
        changed.readLocalIdentityForLoad(isContextCurrent: current),
        throwsStateError);
    expect(changed.reads, 1);
  });

  test(
      'ordinary pending credential mutation rejects local initialization before a read',
      () async {
    final changed = _ChangedIdentity()..mutating = true;
    await expectLater(
        changed.readLocalIdentityForLoad(isContextCurrent: current),
        throwsStateError);
    expect(changed.reads, 0);
  });

  test(
      'old restore approval stays invalid after the same-service local initialization',
      () async {
    final review = await service.reviewLocalIdentityRestore(otherNsec,
        isContextCurrent: current);
    storage.data['molstr.identity.nsec'] = nsec;
    await service.readLocalIdentityForLoad(isContextCurrent: current);
    final writes = storage.writes.length;
    await expectLater(
        service.restoreLocalIdentityReviewed(otherNsec,
            review: review, isContextCurrent: current),
        throwsA(isA<LocalIdentityRestoreException>()));
    expect(storage.writes.length, writes);
  });

  test(
      'existing nested saveIdentity conversion remains fenced and selects the requested identity',
      () async {
    storage.data['molstr.identity.nsec'] = nsec;
    final before = service.mutationGeneration;
    final saved = await service.saveIdentity(otherNsec);
    expect(storage.data['molstr.active.pubkey'], saved.pubkey);
    expect((jsonDecode(storage.data['molstr.accounts.list']!) as List).toSet(),
        {pubkey, saved.pubkey});
    expect(service.mutationGeneration, greaterThan(before));
    expect(service.isMutatingCredentials, isFalse);
  });
}
