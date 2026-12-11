import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'zap_nwc_attempt_journal.dart';

/// Append-only continuity-anchor storage for [ZapNwcJournalContinuity].
///
/// Deliberately omits delete/clear methods so application code cannot wipe or
/// reset an established continuity anchor.
abstract class ZapJournalContinuityStorage {
  Future<String?> readContinuityId();
  Future<void> writeContinuityId(String continuityId);
}

/// Platform secure-storage implementation for the canonical v3 NWC journal.
///
/// Uses [FlutterSecureStorage] (`EncryptedSharedPreferences`/Keystore on
/// Android, Keychain on Apple platforms, libsecret on Linux). This catches
/// uncoordinated deletion or replacement of the SQLite file (or wiping secure
/// storage while the SQLite file remains), but is NOT a hardware monotonic
/// rollback counter: restoring a full-device snapshot of both stores or an
/// older valid copy of the same SQLite file cannot be detected locally.
class SecureZapJournalContinuityStorage implements ZapJournalContinuityStorage {
  SecureZapJournalContinuityStorage({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const storageKey = 'molstr.zap.nwc_attempt_journal.continuity.v3';

  @override
  Future<String?> readContinuityId() => _storage.read(key: storageKey);

  @override
  Future<void> writeContinuityId(String continuityId) =>
      _storage.write(key: storageKey, value: continuityId);
}

enum ZapNwcJournalContinuityStatus {
  /// The canonical SQLite v3 journal and external continuity anchor match.
  ready,

  /// Neither the continuity anchor nor any journal/legacy file exists yet.
  /// Returned only by [ZapNwcJournalContinuity.openExisting], never after an
  /// anchor or file has existed.
  uninitialized,

  /// An anchor existed without the canonical file, a journal/legacy/sidecar
  /// file existed without an anchor, the anchor was malformed, or the SQLite
  /// `journal_meta.continuity_id` did not match the anchor. Fails closed with
  /// no recreation or reset.
  continuityBroken,

  /// The supplied private root path was relative, contained traversal/control
  /// characters, was missing, or involved a symlink.
  invalidPath,

  /// Another operation on this continuity manager or SQLite lock is active.
  busy,

  /// Secure storage, native SQLite, schema/version check, or I/O failed.
  unavailable,
}

class ZapNwcJournalContinuityResult {
  const ZapNwcJournalContinuityResult._(this.status, [this.journal]);

  final ZapNwcJournalContinuityStatus status;

  /// Non-null only when [status] is [ZapNwcJournalContinuityStatus.ready].
  final ZapNwcAttemptJournal? journal;
}

class CanonicalZapNwcJournalPaths {
  const CanonicalZapNwcJournalPaths._({
    required this.directoryPath,
    required this.databasePath,
  });

  final String directoryPath;
  final String databasePath;
}

final _controlChars = RegExp(r'[\x00-\x1f\x7f]');
final _hex64 = RegExp(r'^[a-f0-9]{64}$');

/// Validates an app-owned private directory root and resolves the canonical
/// v3 NWC journal directory and SQLite path without following symlinks.
CanonicalZapNwcJournalPaths? resolveCanonicalZapNwcJournalPath(
  String appPrivateDirectoryPath,
) {
  if (appPrivateDirectoryPath.isEmpty ||
      appPrivateDirectoryPath != appPrivateDirectoryPath.trim() ||
      _controlChars.hasMatch(appPrivateDirectoryPath)) {
    return null;
  }
  final sep = Platform.pathSeparator;
  final isAbsolute = Platform.isWindows
      ? RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(appPrivateDirectoryPath)
      : appPrivateDirectoryPath.startsWith('/');
  if (!isAbsolute) return null;

  final rawSegments = appPrivateDirectoryPath
      .split(RegExp(r'[\\/]'))
      .where((segment) => segment.isNotEmpty)
      .toList();
  if (rawSegments.any((segment) => segment == '.' || segment == '..')) {
    return null;
  }

  final normalizedRoot = Platform.isWindows
      ? '${rawSegments.first}$sep${rawSegments.skip(1).join(sep)}'
      : '/${rawSegments.join('/')}';

  if (FileSystemEntity.typeSync(normalizedRoot, followLinks: false) !=
      FileSystemEntityType.directory) {
    return null;
  }

  final journalDir = '$normalizedRoot${sep}zap_nwc_journal';
  final dirType = FileSystemEntity.typeSync(journalDir, followLinks: false);
  if (dirType != FileSystemEntityType.notFound &&
      dirType != FileSystemEntityType.directory) {
    return null;
  }

  final dbPath = '$journalDir${sep}attempts_v3.sqlite';
  final dbType = FileSystemEntity.typeSync(dbPath, followLinks: false);
  if (dbType != FileSystemEntityType.notFound &&
      dbType != FileSystemEntityType.file) {
    return null;
  }

  return CanonicalZapNwcJournalPaths._(
    directoryPath: journalDir,
    databasePath: dbPath,
  );
}

/// Coordinates canonical private path validation, external continuity-anchor
/// verification, and fail-closed open vs explicit first-time provisioning.
///
/// Normal recovery/lookup/payment code must call [openExisting] and treat
/// [ZapNwcJournalContinuityStatus.uninitialized] as requiring explicit
/// first-time provisioning only when no prior wallet-zap state existed, while
/// treating [ZapNwcJournalContinuityStatus.continuityBroken] and
/// [ZapNwcJournalContinuityStatus.unavailable] as permanent fail-closed stops.
class ZapNwcJournalContinuity {
  ZapNwcJournalContinuity({
    required this.appPrivateDirectoryPath,
    required ZapJournalContinuityStorage continuityStorage,
    @visibleForTesting String Function()? generateContinuityIdForTesting,
  })  : _continuityStorage = continuityStorage,
        _generateId = generateContinuityIdForTesting ?? _generateSecureHex64;

  final String appPrivateDirectoryPath;
  final ZapJournalContinuityStorage _continuityStorage;
  final String Function() _generateId;
  bool _busy = false;

  static const _legacyOrSidecarFileNames = <String>[
    'attempts.sqlite',
    'attempts.sqlite-journal',
    'attempts.sqlite-wal',
    'attempts.sqlite-shm',
    'attempts_v2.sqlite',
    'attempts_v2.sqlite-journal',
    'attempts_v2.sqlite-wal',
    'attempts_v2.sqlite-shm',
    'attempts_v3.sqlite-journal',
    'attempts_v3.sqlite-wal',
    'attempts_v3.sqlite-shm',
  ];

  static String _generateSecureHex64() {
    final rng = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 32; i++) {
      buffer.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  bool _hasAnyJournalArtifacts(CanonicalZapNwcJournalPaths paths) {
    if (FileSystemEntity.typeSync(paths.databasePath, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return true;
    }
    if (FileSystemEntity.typeSync(paths.directoryPath, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    final sep = Platform.pathSeparator;
    for (final name in _legacyOrSidecarFileNames) {
      if (FileSystemEntity.typeSync(
            '${paths.directoryPath}$sep$name',
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        return true;
      }
    }
    // Any other unexpected entry inside the dedicated journal directory is
    // also treated as pre-existing state so provisioning never overwrites or
    // ignores unknown artifacts.
    return Directory(paths.directoryPath)
        .listSync(followLinks: false)
        .isNotEmpty;
  }

  /// Opens and validates an existing canonical v3 journal without creating or
  /// resetting any file or continuity anchor.
  Future<ZapNwcJournalContinuityResult> openExisting() async {
    if (_busy) {
      return const ZapNwcJournalContinuityResult._(
        ZapNwcJournalContinuityStatus.busy,
      );
    }
    _busy = true;
    try {
      final paths = resolveCanonicalZapNwcJournalPath(appPrivateDirectoryPath);
      if (paths == null) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.invalidPath,
        );
      }

      final String? storedRaw;
      try {
        storedRaw = await _continuityStorage.readContinuityId();
      } catch (_) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.unavailable,
        );
      }

      final dbExists =
          FileSystemEntity.typeSync(paths.databasePath, followLinks: false) ==
              FileSystemEntityType.file;

      if (storedRaw == null || storedRaw.isEmpty) {
        if (_hasAnyJournalArtifacts(paths)) {
          return const ZapNwcJournalContinuityResult._(
            ZapNwcJournalContinuityStatus.continuityBroken,
          );
        }
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.uninitialized,
        );
      }

      final normalizedAnchor = storedRaw.toLowerCase();
      if (storedRaw != normalizedAnchor || !_hex64.hasMatch(normalizedAnchor)) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.continuityBroken,
        );
      }

      if (!dbExists) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.continuityBroken,
        );
      }

      final journal = ZapNwcAttemptJournal(
        paths.databasePath,
        continuityId: normalizedAnchor,
      );
      final verified = await journal.verify();
      return switch (verified) {
        ZapNwcJournalVerifyStatus.ok => ZapNwcJournalContinuityResult._(
            ZapNwcJournalContinuityStatus.ready,
            journal,
          ),
        ZapNwcJournalVerifyStatus.continuityMismatch =>
          const ZapNwcJournalContinuityResult._(
            ZapNwcJournalContinuityStatus.continuityBroken,
          ),
        ZapNwcJournalVerifyStatus.busy => const ZapNwcJournalContinuityResult._(
            ZapNwcJournalContinuityStatus.busy,
          ),
        ZapNwcJournalVerifyStatus.invalid ||
        ZapNwcJournalVerifyStatus.unavailable =>
          const ZapNwcJournalContinuityResult._(
            ZapNwcJournalContinuityStatus.unavailable,
          ),
      };
    } catch (_) {
      return const ZapNwcJournalContinuityResult._(
        ZapNwcJournalContinuityStatus.unavailable,
      );
    } finally {
      _busy = false;
    }
  }

  /// Explicit one-time provisioning for a genuinely new installation.
  ///
  /// Refuses to run if a continuity anchor already exists OR if any file
  /// already exists inside `<appPrivateDirectoryPath>/zap_nwc_journal`. Writes
  /// and verifies the continuity anchor BEFORE creating the SQLite file so an
  /// interrupted provisioning fails closed on restart rather than silently
  /// resetting state.
  Future<ZapNwcJournalContinuityResult> provisionFirstTime() async {
    if (_busy) {
      return const ZapNwcJournalContinuityResult._(
        ZapNwcJournalContinuityStatus.busy,
      );
    }
    _busy = true;
    try {
      final paths = resolveCanonicalZapNwcJournalPath(appPrivateDirectoryPath);
      if (paths == null) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.invalidPath,
        );
      }

      final String? existingAnchor;
      try {
        existingAnchor = await _continuityStorage.readContinuityId();
      } catch (_) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.unavailable,
        );
      }

      if (existingAnchor != null && existingAnchor.isNotEmpty) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.continuityBroken,
        );
      }

      if (_hasAnyJournalArtifacts(paths)) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.continuityBroken,
        );
      }

      final dirType =
          FileSystemEntity.typeSync(paths.directoryPath, followLinks: false);
      if (dirType == FileSystemEntityType.notFound) {
        Directory(paths.directoryPath).createSync();
      }
      if (FileSystemEntity.typeSync(paths.directoryPath, followLinks: false) !=
          FileSystemEntityType.directory) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.invalidPath,
        );
      }
      if (_hasAnyJournalArtifacts(paths)) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.continuityBroken,
        );
      }

      final candidateAnchor = _generateId();
      if (!_hex64.hasMatch(candidateAnchor)) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.unavailable,
        );
      }

      try {
        await _continuityStorage.writeContinuityId(candidateAnchor);
        final readBack = await _continuityStorage.readContinuityId();
        if (readBack != candidateAnchor) {
          return const ZapNwcJournalContinuityResult._(
            ZapNwcJournalContinuityStatus.unavailable,
          );
        }
      } catch (_) {
        return const ZapNwcJournalContinuityResult._(
          ZapNwcJournalContinuityStatus.unavailable,
        );
      }

      final journal = ZapNwcAttemptJournal(
        paths.databasePath,
        continuityId: candidateAnchor,
      );
      final created = await journal.initializeNew();
      if (created != ZapNwcJournalResult.created) {
        return ZapNwcJournalContinuityResult._(
          created == ZapNwcJournalResult.busy
              ? ZapNwcJournalContinuityStatus.busy
              : ZapNwcJournalContinuityStatus.unavailable,
        );
      }

      final verified = await journal.verify();
      if (verified != ZapNwcJournalVerifyStatus.ok) {
        return ZapNwcJournalContinuityResult._(
          verified == ZapNwcJournalVerifyStatus.busy
              ? ZapNwcJournalContinuityStatus.busy
              : ZapNwcJournalContinuityStatus.unavailable,
        );
      }

      return ZapNwcJournalContinuityResult._(
        ZapNwcJournalContinuityStatus.ready,
        journal,
      );
    } catch (_) {
      return const ZapNwcJournalContinuityResult._(
        ZapNwcJournalContinuityStatus.unavailable,
      );
    } finally {
      _busy = false;
    }
  }
}
