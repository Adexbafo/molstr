// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;

import 'amber_signer.dart';
import 'bunker_session.dart';
import 'nip19.dart';
import 'nostr_event.dart';
import 'note_pow.dart';
import '../security/context_mutation_fence.dart';

enum IdentityType {
  localKey,
  amber,
  bunker;

  String get label => switch (this) {
        IdentityType.localKey => 'Local key',
        IdentityType.amber => 'Amber',
        IdentityType.bunker => 'Remote signer',
      };
}

class Identity {
  const Identity({
    required this.pubkey,
    required this.npub,
    this.type = IdentityType.localKey,
  });

  final String pubkey;
  final String npub;
  final IdentityType type;
}

class GeneratedIdentity {
  const GeneratedIdentity({
    required this.identity,
    required this.nsec,
  });

  final Identity identity;
  final String nsec;
}

class IdentityService {
  static final _credentialFence = ContextMutationFence();
  static bool _restoreInProgress = false;

  static Future<T> _mutateCredentials<T>(Future<T> Function() mutation) {
    if (_restoreInProgress) {
      throw const LocalIdentityRestoreException('restore-busy');
    }
    return _credentialFence.mutate(mutation);
  }

  int get mutationGeneration => _credentialFence.generation;
  bool get isMutatingCredentials => _credentialFence.isMutating;
  static const _legacyNsecStorageKey = 'molstr.identity.nsec';
  static const _activePubkeyStorageKey = 'molstr.active.pubkey';
  static const _accountsListStorageKey = 'molstr.accounts.list';
  static const _nsecPrefix = 'molstr.nsec.';
  static const _typePrefix = 'molstr.identity.type.';
  static const _amberPackagePrefix = 'molstr.amber.package.';
  static const _bunkerPrefix = 'molstr.bunker.';
  static const _bunkerSessionPrefix = 'molstr.bunker.session.';
  static final _pubkeyPattern = RegExp(r'^[0-9a-f]{64}$');

  IdentityService({
    FlutterSecureStorage? storage,
    AmberSigner amberSigner = const AmberSigner(),
    BunkerSessionFactory bunkerSessionFactory = NdkBunkerSession.connect,
  })  : _storage = storage ?? const FlutterSecureStorage(),
        _amberSigner = amberSigner,
        _bunkerSessionFactory = bunkerSessionFactory;

  final FlutterSecureStorage _storage;
  final AmberSigner _amberSigner;
  final BunkerSessionFactory _bunkerSessionFactory;
  BunkerSession? _bunkerSession;

  GeneratedIdentity generateIdentity() {
    final random = Random.secure();

    for (var attempt = 0; attempt < 20; attempt++) {
      final bytes = List<int>.generate(
        32,
        (_) => random.nextInt(256),
        growable: false,
      );

      final privateKeyHex = Nip19.bytesToHex(bytes);

      try {
        final publicKeyHex = bip340.getPublicKey(privateKeyHex);

        return GeneratedIdentity(
          nsec: Nip19.nsecFromHex(privateKeyHex),
          identity: Identity(
            pubkey: publicKeyHex,
            npub: Nip19.npubFromHex(publicKeyHex),
          ),
        );
      } catch (_) {
        continue;
      }
    }

    throw StateError('Could not generate a valid Nostr key.');
  }

  _LegacyIdentityInitialization? _legacyInitialization;
  _LegacyIdentityInitialization? _completedLegacyInitialization;

  /// Coalesce the existing local schema conversion on this service. Keep its
  /// credential fence: a conversion must still invalidate all older approvals.
  Future<void> _migrateLegacy() {
    final pending = _legacyInitialization;
    if (pending != null) return pending.done.future;
    final run = _LegacyIdentityInitialization(
        mutationGeneration, !isMutatingCredentials);
    _legacyInitialization = run;
    _migrateLegacyOnce(run).then((_) {
      if (identical(_legacyInitialization, run)) _legacyInitialization = null;
      run.done.complete();
    }, onError: (Object error, StackTrace stack) {
      if (identical(_legacyInitialization, run)) _legacyInitialization = null;
      run.done.completeError(error, stack);
    });
    return run.done.future;
  }

  Future<void> _migrateLegacyOnce(_LegacyIdentityInitialization run) async {
    void requireGeneration(int expected) {
      // Nested ordinary credential mutations retain their existing behavior,
      // but never issue an initialization receipt. A clean-start conversion
      // cannot continue past an intervening account mutation.
      if (run.startedIdle && mutationGeneration != expected) {
        throw StateError(
            'Account changed during local identity initialization.');
      }
    }

    final legacyNsec = await _storage.read(key: _legacyNsecStorageKey);
    if (legacyNsec != null && legacyNsec.isNotEmpty) {
      requireGeneration(run.generation);
      await _mutateCredentials(() async {
        final identity = identityFromNsec(legacyNsec.trim());
        requireGeneration(run.generation + 1);
        await _storage.write(
          key: '$_nsecPrefix${identity.pubkey}',
          value: legacyNsec.trim(),
        );
        requireGeneration(run.generation + 1);
        await _storage.write(
          key: _accountsListStorageKey,
          value: jsonEncode([identity.pubkey]),
        );
        requireGeneration(run.generation + 1);
        await _storage.write(
          key: _activePubkeyStorageKey,
          value: identity.pubkey,
        );
        requireGeneration(run.generation + 1);
        await _storage.delete(key: _legacyNsecStorageKey);
        requireGeneration(run.generation + 1);
      });
      if (run.startedIdle &&
          !isMutatingCredentials &&
          mutationGeneration == run.generation + 2) {
        run.completedGeneration = mutationGeneration;
        _completedLegacyInitialization = run;
      }
    }
  }

  /// Fresh local configuration load only, never an approval/consent rebase.
  /// Accepts stable identity reads or exactly the fenced legacy conversion
  /// performed/joined by this service. Any other credential change is a stop.
  /// Overridden currentIdentity implementations retain their existing read seam.
  Future<LocalIdentityLoadSnapshot> readLocalIdentityForLoad({
    required bool Function() isContextCurrent,
  }) async {
    final before = mutationGeneration;
    final pending = _legacyInitialization;
    final wasMutating = isMutatingCredentials;
    final canJoin = pending != null &&
        pending.startedIdle &&
        (before == pending.generation || before == pending.generation + 1);
    final expectedStart = canJoin ? pending.generation : before;
    final previous = _completedLegacyInitialization;
    if (!isContextCurrent() || (wasMutating && !canJoin)) {
      throw StateError('Local identity load context changed.');
    }
    final identity = await currentIdentity();
    final after = mutationGeneration;
    final completed = _completedLegacyInitialization;
    final initializedHere = completed != null &&
        !identical(completed, previous) &&
        completed.startedIdle &&
        completed.generation == expectedStart &&
        completed.completedGeneration == expectedStart + 2 &&
        after == completed.completedGeneration;
    if (!isContextCurrent() ||
        isMutatingCredentials ||
        ((after != before || wasMutating) && !initializedHere)) {
      throw StateError('Local identity load context changed.');
    }
    return LocalIdentityLoadSnapshot._(identity, after);
  }

  Future<List<Identity>> listIdentities() async {
    await _migrateLegacy();
    final rawList = await _storage.read(key: _accountsListStorageKey);
    if (rawList == null || rawList.isEmpty) return const [];

    try {
      final pubkeys = List<String>.from(jsonDecode(rawList));
      final identities = <Identity>[];
      for (final pubkey in pubkeys) {
        identities.add(await _identityFor(pubkey));
      }
      return identities;
    } catch (_) {
      return const [];
    }
  }

  Future<Identity?> currentIdentity() async {
    await _migrateLegacy();
    final activePubkey = await _storage.read(key: _activePubkeyStorageKey);
    if (activePubkey == null || activePubkey.trim().isEmpty) return null;
    return _identityFor(activePubkey.trim());
  }

  Future<Identity> _identityFor(String pubkey) async {
    final normalized = pubkey.trim().toLowerCase();
    final storedType = await _storage.read(key: '$_typePrefix$normalized') ??
        (normalized != pubkey
            ? await _storage.read(key: '$_typePrefix$pubkey')
            : null);
    final type = IdentityType.values.firstWhere(
      (value) => value.name == storedType,
      orElse: () => IdentityType.localKey,
    );
    return Identity(
      pubkey: normalized,
      npub: Nip19.npubFromHex(normalized),
      type: type,
    );
  }

  Future<void> switchAccount(String pubkey) => _mutateCredentials(() async {
        final normalized = pubkey.trim().toLowerCase();
        final current = await _storage.read(key: _activePubkeyStorageKey);
        if (current != normalized && _bunkerSession?.pubkey == current) {
          await _disposeBunkerSession();
        }
        await _storage.write(key: _activePubkeyStorageKey, value: normalized);
      });

  Future<Identity> saveIdentity(String nsec) => _mutateCredentials(() async {
        await _migrateLegacy();
        final normalized = nsec.trim();
        final identity = identityFromNsec(normalized);
        if (_bunkerSession?.pubkey == identity.pubkey) {
          await _disposeBunkerSession();
        }

        await _storage.write(
          key: '$_nsecPrefix${identity.pubkey}',
          value: normalized,
        );
        await _storage.write(
          key: '$_typePrefix${identity.pubkey}',
          value: IdentityType.localKey.name,
        );
        await _storage.delete(key: '$_amberPackagePrefix${identity.pubkey}');
        await _storage.delete(key: '$_bunkerPrefix${identity.pubkey}');
        await _storage.delete(key: '$_bunkerSessionPrefix${identity.pubkey}');

        final existing = await listIdentities();
        final pubkeys = existing.map((i) => i.pubkey).toSet()
          ..add(identity.pubkey);
        await _storage.write(
          key: _accountsListStorageKey,
          value: jsonEncode(pubkeys.toList()),
        );

        await switchAccount(identity.pubkey);
        return identity;
      });

  /// Read-only review of a single-key restore. Never invokes legacy migration,
  /// external signers, account replacement, wallet storage or payment journals.
  Future<LocalIdentityRestoreReview> reviewLocalIdentityRestore(
    String nsec, {
    required bool Function() isContextCurrent,
  }) async {
    final generation = mutationGeneration;
    void requireCurrent() {
      if (!isContextCurrent() ||
          isMutatingCredentials ||
          _restoreWriteFailed ||
          mutationGeneration != generation ||
          _restoreInProgress) {
        throw const LocalIdentityRestoreException('context-changed');
      }
    }

    requireCurrent();
    final identity = identityFromNsec(nsec);
    final snapshot = await _readEmptyRestoreTarget(identity.pubkey);
    requireCurrent();
    return LocalIdentityRestoreReview._(this, identity, generation, snapshot);
  }

  Future<String?> _readEmptyRestoreTarget(String pubkey) async {
    // Do not use listIdentities/currentIdentity: those may migrate legacy state
    // or treat malformed account lists as empty. Presence is not permission to
    // adopt, repair, clear or overwrite it.
    final legacy = await _storage.read(key: _legacyNsecStorageKey);
    final accounts = await _storage.read(key: _accountsListStorageKey);
    final active = await _storage.read(key: _activePubkeyStorageKey);
    if (legacy != null || active != null) {
      throw const LocalIdentityRestoreException('destination-not-empty');
    }
    if (accounts != null) {
      Object? decoded;
      try {
        decoded = jsonDecode(accounts);
      } catch (_) {
        throw const LocalIdentityRestoreException('destination-not-empty');
      }
      if (decoded is! List || decoded.isNotEmpty) {
        throw const LocalIdentityRestoreException('destination-not-empty');
      }
    }
    for (final prefix in [
      _nsecPrefix,
      _typePrefix,
      _amberPackagePrefix,
      _bunkerPrefix,
      _bunkerSessionPrefix
    ]) {
      if (await _storage.read(key: '$prefix$pubkey') != null) {
        throw const LocalIdentityRestoreException('destination-not-empty');
      }
    }
    return accounts;
  }

  /// Imports only into an empty identity registry after a fresh explicit review.
  /// Secure-storage writes are not an OS transaction. Once a write is admitted,
  /// cancellation cannot undo it. Failure leaves any written markers in place,
  /// blocks another restore on the same service, and never deletes/rolls back.
  Future<Identity> restoreLocalIdentityReviewed(
    String nsec, {
    required LocalIdentityRestoreReview review,
    required bool Function() isContextCurrent,
  }) async {
    if (!identical(review._service, this) ||
        review._consumed ||
        review._age.elapsed >= const Duration(minutes: 2) ||
        !isContextCurrent() ||
        isMutatingCredentials ||
        _restoreInProgress ||
        mutationGeneration != review._generation ||
        _restoreWriteFailed) {
      throw const LocalIdentityRestoreException('context-changed');
    }
    final identity = identityFromNsec(nsec);
    if (identity.pubkey != review.identity.pubkey) {
      throw const LocalIdentityRestoreException('context-changed');
    }
    review._consumed = true;
    _restoreInProgress = true;
    var writesStarted = false;
    try {
      return await _credentialFence.mutate(() async {
        void requireCurrent() {
          if (!isContextCurrent() ||
              mutationGeneration != review._generation + 1 ||
              review._age.elapsed >= const Duration(minutes: 2)) {
            throw const LocalIdentityRestoreException('context-changed');
          }
        }

        requireCurrent();
        final snapshot = await _readEmptyRestoreTarget(identity.pubkey);
        requireCurrent();
        if (snapshot != review._accountsSnapshot) {
          throw const LocalIdentityRestoreException('context-changed');
        }
        Future<void> write(String key, String value) async {
          requireCurrent();
          writesStarted = true;
          await _storage.write(key: key, value: value);
          requireCurrent();
        }

        await write('$_nsecPrefix${identity.pubkey}', nsec.trim());
        await write(
            '$_typePrefix${identity.pubkey}', IdentityType.localKey.name);
        await write(_accountsListStorageKey, jsonEncode([identity.pubkey]));
        // The public confirmation explicitly authorizes selecting this identity
        // on an empty registry. Existing active accounts are never replaced.
        await write(_activePubkeyStorageKey, identity.pubkey);
        return identity;
      });
    } catch (_) {
      if (writesStarted) {
        _restoreWriteFailed = true;
        throw const LocalIdentityRestoreException('partial-write');
      }
      rethrow;
    } finally {
      _restoreInProgress = false;
    }
  }

  bool _restoreWriteFailed = false;

  Future<Identity> connectAmber() => _mutateCredentials(() async {
        if (!Platform.isAndroid) {
          throw UnsupportedError('Amber sign-in is available only on Android.');
        }
        final account = await _amberSigner.getPublicKey();
        final pubkey = account.pubkey.toLowerCase();
        _validatePubkey(pubkey);
        final identity = Identity(
          pubkey: pubkey,
          npub: Nip19.npubFromHex(pubkey),
          type: IdentityType.amber,
        );
        await _saveExternalIdentity(
          identity,
          providerKey: '$_amberPackagePrefix$pubkey',
          providerValue: account.packageName,
        );
        return identity;
      });

  Future<Identity> connectBunker(String connectionString) =>
      _mutateCredentials(() async {
        final normalized = connectionString.trim();
        validateBunkerConnectionString(normalized);
        final session = await _bunkerSessionFactory(normalized);
        try {
          final pubkey = session.pubkey.toLowerCase();
          _validatePubkey(pubkey);
          final identity = Identity(
            pubkey: pubkey,
            npub: Nip19.npubFromHex(pubkey),
            type: IdentityType.bunker,
          );
          await _saveExternalIdentity(
            identity,
            providerKey: '$_bunkerPrefix$pubkey',
            providerValue: normalized,
            bunkerSessionState: session.sessionState,
          );
          await _disposeBunkerSession();
          _bunkerSession = session;
          return identity;
        } catch (_) {
          await session.dispose();
          rethrow;
        }
      });

  Future<void> _saveExternalIdentity(
    Identity identity, {
    required String providerKey,
    required String providerValue,
    String? bunkerSessionState,
  }) async {
    final existing = await listIdentities();
    final saved = existing.where((item) => item.pubkey == identity.pubkey);
    if (saved.isNotEmpty && saved.first.type != identity.type) {
      throw StateError(
        'This identity is already stored with a different sign-in method. '
        'Remove it before connecting this signer.',
      );
    }

    await _storage.write(
      key: '$_typePrefix${identity.pubkey}',
      value: identity.type.name,
    );
    await _storage.write(key: providerKey, value: providerValue);
    if (bunkerSessionState != null) {
      await _storage.write(
        key: '$_bunkerSessionPrefix${identity.pubkey}',
        value: bunkerSessionState,
      );
    }
    final pubkeys = existing.map((item) => item.pubkey).toSet()
      ..add(identity.pubkey);
    await _storage.write(
      key: _accountsListStorageKey,
      value: jsonEncode(pubkeys.toList()),
    );
    await switchAccount(identity.pubkey);
  }

  /// Returns local key material only. External signer identities never expose
  /// their key through this API.
  Future<String?> currentNsecHex() async {
    final active = await currentIdentity();
    if (active == null || active.type != IdentityType.localKey) return null;
    final nsec = await _storage.read(key: '$_nsecPrefix${active.pubkey}');
    if (nsec == null || nsec.isEmpty) return null;
    return Nip19.hexFromNsec(nsec);
  }

  Future<String?> currentPublicKeyHex() async {
    final active = await currentIdentity();
    return active?.pubkey;
  }

  Future<bool> canSignCurrentIdentity() async {
    final active = await currentIdentity();
    if (active == null) return false;
    return active.type != IdentityType.localKey ||
        await currentNsecHex() != null;
  }

  Future<void> signOut() => _mutateCredentials(() async {
        final active = await currentIdentity();
        if (active?.type == IdentityType.bunker) {
          await _removeIdentityStorage(active!.pubkey);
          await _storage.delete(key: _activePubkeyStorageKey);
          await _disposeBunkerSession();
          return;
        }
        await _storage.delete(key: _activePubkeyStorageKey);
      });

  Future<void> removeAccount(String pubkey) => _mutateCredentials(() async {
        final active = await _storage.read(key: _activePubkeyStorageKey);
        await _removeIdentityStorage(pubkey);
        final existing = await listIdentities();
        final updated = existing
            .where((i) => i.pubkey != pubkey)
            .map((i) => i.pubkey)
            .toList();

        await _storage.write(
          key: _accountsListStorageKey,
          value: jsonEncode(updated),
        );

        if (_bunkerSession?.pubkey == pubkey) {
          await _disposeBunkerSession();
        }
        if (active == pubkey) {
          if (updated.isNotEmpty) {
            await switchAccount(updated.first);
          } else {
            await signOut();
          }
        }
      });

  Future<void> _removeIdentityStorage(String pubkey) async {
    await _storage.delete(key: '$_nsecPrefix$pubkey');
    await _storage.delete(key: '$_typePrefix$pubkey');
    await _storage.delete(key: '$_amberPackagePrefix$pubkey');
    await _storage.delete(key: '$_bunkerPrefix$pubkey');
    await _storage.delete(key: '$_bunkerSessionPrefix$pubkey');
    final existing = await listIdentities();
    final updated =
        existing.where((identity) => identity.pubkey != pubkey).toList();
    await _storage.write(
      key: _accountsListStorageKey,
      value: jsonEncode(updated.map((identity) => identity.pubkey).toList()),
    );
  }

  Future<void> deleteIdentity() => _mutateCredentials(() async {
        final active = await currentIdentity();
        if (active != null) {
          await removeAccount(active.pubkey);
        }
      });

  Future<void> _disposeBunkerSession() async {
    final session = _bunkerSession;
    _bunkerSession = null;
    await session?.dispose();
  }

  Future<BunkerSession> _activeBunkerSession(Identity identity) async {
    final existing = _bunkerSession;
    if (existing != null && existing.pubkey == identity.pubkey) {
      return existing;
    }
    await _disposeBunkerSession();
    final connectionString =
        await _storage.read(key: '$_bunkerPrefix${identity.pubkey}');
    if (connectionString == null || connectionString.isEmpty) {
      throw StateError('No bunker connection is stored for this account.');
    }
    final sessionState =
        await _storage.read(key: '$_bunkerSessionPrefix${identity.pubkey}');
    final session = await _bunkerSessionFactory(connectionString, sessionState);
    if (session.pubkey.toLowerCase() != identity.pubkey) {
      await session.dispose();
      throw StateError('The bunker connected a different identity.');
    }
    if (sessionState == null) {
      await _storage.write(
        key: '$_bunkerSessionPrefix${identity.pubkey}',
        value: session.sessionState,
      );
    }
    _bunkerSession = session;
    return session;
  }

  Future<String> _amberPackage(Identity identity) async {
    final packageName =
        await _storage.read(key: '$_amberPackagePrefix${identity.pubkey}');
    if (packageName == null || packageName.isEmpty) {
      throw StateError('No Amber signer is stored for this account.');
    }
    return packageName;
  }

  void _validatePubkey(String pubkey) {
    if (!_pubkeyPattern.hasMatch(pubkey)) {
      throw const FormatException('The signer returned an invalid public key.');
    }
  }

  Identity identityFromNsec(String nsec) {
    final privateKeyHex = Nip19.hexFromNsec(nsec);
    final publicKeyHex = bip340.getPublicKey(privateKeyHex);

    return Identity(
      pubkey: publicKeyHex,
      npub: Nip19.npubFromHex(publicKeyHex),
    );
  }

  Future<NostrEvent> signMinedTextNote({
    required String content,
    required List<List<String>> tags,
    required int bits,
  }) async {
    final sender = await currentIdentity();
    if (sender == null) {
      throw const NotePowException('Connect a key in Profile first.');
    }

    final mined = await mineTextNote(
      pubkey: sender.pubkey,
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      content: content,
      tags: tags,
      bits: bits,
    );

    final event = await signEvent(
      kind: 1,
      content: content,
      tags: mined.tags,
      createdAt: mined.createdAt,
    );

    if (event.pubkey != sender.pubkey ||
        event.id != mined.id ||
        (await currentIdentity())?.pubkey != sender.pubkey) {
      throw const NotePowException(
          'Could not sign the mined note. Nothing was sent.');
    }
    return event;
  }

  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) async {
    final active = await currentIdentity();
    if (active == null) {
      throw StateError('No identity connected.');
    }

    final timestamp =
        createdAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    switch (active.type) {
      case IdentityType.localKey:
        final nsec = await _storage.read(key: '$_nsecPrefix${active.pubkey}');
        if (nsec == null || nsec.isEmpty) {
          throw StateError('No private key available for signing.');
        }
        return NostrEvent.sign(
          privateKeyHex: Nip19.hexFromNsec(nsec),
          kind: kind,
          content: content,
          tags: tags,
          createdAt: timestamp,
        );
      case IdentityType.amber:
        final packageName = await _amberPackage(active);
        final id = NostrEvent.computeId(
          pubkey: active.pubkey,
          createdAt: timestamp,
          kind: kind,
          tags: tags,
          content: content,
        );
        final response = await _amberSigner.signEvent(
          event: {
            'kind': kind,
            'content': content,
            'tags': tags,
            'created_at': timestamp,
          },
          currentUser: active.pubkey,
          packageName: packageName,
          requestId: id,
        );
        final rawEvent = response['event'];
        final signature = response['result'];
        final signedEvent = rawEvent == null && signature is String
            ? {
                'id': id,
                'pubkey': active.pubkey,
                'created_at': timestamp,
                'kind': kind,
                'tags': tags,
                'content': content,
                'sig': signature,
              }
            : _decodeSignedEvent(rawEvent);
        return _validateSignedEvent(
          signedEvent,
          active: active,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: timestamp,
        );
      case IdentityType.bunker:
        final session = await _activeBunkerSession(active);
        final signedEvent = await session.signEvent(
          kind: kind,
          content: content,
          tags: tags,
          createdAt: timestamp,
        );
        return _validateSignedEvent(
          signedEvent.toJson(),
          active: active,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: timestamp,
        );
    }
  }

  Future<String> encryptNip44({
    required String plaintext,
    required String recipientPubkey,
  }) async {
    final active = await currentIdentity();
    if (active == null) throw StateError('No identity connected.');
    switch (active.type) {
      case IdentityType.localKey:
        final privateKey = await currentNsecHex();
        if (privateKey == null) {
          throw StateError('No private key available for encryption.');
        }
        return nip44.Nip44.encryptMessage(
          plaintext,
          privateKey,
          recipientPubkey,
        );
      case IdentityType.amber:
        return _amberSigner.encryptNip44(
          plaintext: plaintext,
          recipientPubkey: recipientPubkey,
          currentUser: active.pubkey,
          packageName: await _amberPackage(active),
        );
      case IdentityType.bunker:
        final result = await (await _activeBunkerSession(active)).encryptNip44(
          plaintext: plaintext,
          recipientPubkey: recipientPubkey,
        );
        if (result == null) {
          throw StateError('The remote signer returned no ciphertext.');
        }
        return result;
    }
  }

  /// Ask Amber only through its remembered-permission provider. No approval
  /// activity is opened. A null result means foreground approval may be needed.
  Future<String?> tryAmberDecryptNip44({
    required String ciphertext,
    required String senderPubkey,
    required String expectedPubkey,
  }) async {
    final active = await currentIdentity();
    if (active == null ||
        active.type != IdentityType.amber ||
        active.pubkey.toLowerCase() != expectedPubkey.toLowerCase()) {
      throw StateError('The active account changed.');
    }
    return _amberSigner.tryDecryptNip44(
      ciphertext: ciphertext,
      senderPubkey: senderPubkey,
      currentUser: active.pubkey,
      packageName: await _amberPackage(active),
    );
  }

  Future<String?> decryptAmberNip44ForAccount({
    required String ciphertext,
    required String senderPubkey,
    required String expectedPubkey,
  }) async {
    final active = await currentIdentity();
    if (active == null ||
        active.type != IdentityType.amber ||
        active.pubkey.toLowerCase() != expectedPubkey.toLowerCase()) {
      throw StateError('The active account changed.');
    }
    final packageName = await _amberPackage(active);
    return _amberSigner.decryptNip44(
      ciphertext: ciphertext,
      senderPubkey: senderPubkey,
      currentUser: active.pubkey,
      packageName: packageName,
    );
  }

  Future<String?> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
  }) async {
    final active = await currentIdentity();
    if (active == null) return null;
    switch (active.type) {
      case IdentityType.localKey:
        final privateKey = await currentNsecHex();
        if (privateKey == null) return null;
        return nip44.Nip44.decryptMessage(
          ciphertext,
          privateKey,
          senderPubkey,
        );
      case IdentityType.amber:
        return _amberSigner.decryptNip44(
          ciphertext: ciphertext,
          senderPubkey: senderPubkey,
          currentUser: active.pubkey,
          packageName: await _amberPackage(active),
        );
      case IdentityType.bunker:
        return (await _activeBunkerSession(active)).decryptNip44(
          ciphertext: ciphertext,
          senderPubkey: senderPubkey,
        );
    }
  }

  Map<String, dynamic> _decodeSignedEvent(Object? raw) {
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw StateError('The signer returned an invalid event response.');
  }

  NostrEvent _validateSignedEvent(
    Map<String, dynamic> raw, {
    required Identity active,
    required int kind,
    required String content,
    required List<List<String>> tags,
    required int createdAt,
  }) {
    final event = NostrEvent.fromJsonVerified(raw);
    if (event == null ||
        event.pubkey.toLowerCase() != active.pubkey.toLowerCase() ||
        event.kind != kind ||
        event.content != content ||
        event.createdAt != createdAt ||
        jsonEncode(event.tags) != jsonEncode(tags)) {
      throw StateError('The signer returned an invalid signed event.');
    }
    return event;
  }
}

/// Public metadata only: no recovered key or recovery-file material is retained.
class LocalIdentityRestoreReview {
  LocalIdentityRestoreReview._(
      this._service, this.identity, this._generation, this._accountsSnapshot);
  final IdentityService _service;
  final Identity identity;
  final int _generation;
  final String? _accountsSnapshot;
  final Stopwatch _age = Stopwatch()..start();
  bool _consumed = false;
}

/// Stable, non-secret reason. Never contains input keys, paths or raw errors.
class LocalIdentityRestoreException implements Exception {
  const LocalIdentityRestoreException(this.code);
  final String code;
  @override
  String toString() => 'Local identity restore unavailable ($code).';
}

/// Non-secret snapshot for a fresh local load, not a signing/payment approval.
class LocalIdentityLoadSnapshot {
  const LocalIdentityLoadSnapshot._(this.identity, this.generation);
  final Identity? identity;
  final int generation;
}

class _LegacyIdentityInitialization {
  _LegacyIdentityInitialization(this.generation, this.startedIdle);
  final int generation;
  final bool startedIdle;
  final done = Completer<void>();
  int? completedGeneration;
}
