import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'zap_invoice_preflight.dart';
import 'zap_sqlite_library.dart';

/// Result of an isolated journal operation, never authorization to pay.
enum ZapNwcJournalResult {
  created,
  reserved,
  duplicate,
  requestConflict,
  invalid,
  full,
  busy,

  /// For reserve, failure to observe the result is not proof of no commit.
  /// Callers must keep this outcome uncertain and must not authorize a retry.
  unavailable,
}

enum ZapNwcJournalLookupStatus {
  found,
  notFound,
  invalid,
  busy,
  unavailable,
}

enum ZapNwcJournalVerifyStatus {
  ok,
  continuityMismatch,
  invalid,
  busy,
  unavailable,
}

/// An observation from the private journal, not proof that anything was sent.
class ZapNwcJournalLookup {
  const ZapNwcJournalLookup._(
    this.status, {
    this.walletPubkey,
    this.requestId,
  });

  final ZapNwcJournalLookupStatus status;
  final String? walletPubkey;
  final String? requestId;

  /// Checks whether a found record was bound to [expectedWalletPubkey].
  /// A false result on a [ZapNwcJournalLookupStatus.found] row means another
  /// wallet was recorded for this payment hash; both remain unknown/blocked.
  bool matchesWallet(String expectedWalletPubkey) =>
      status == ZapNwcJournalLookupStatus.found &&
      _hex.hasMatch(expectedWalletPubkey) &&
      walletPubkey == expectedWalletPubkey.toLowerCase();
}

/// An isolated persistent NWC payment-attempt reservation journal (schema v3).
///
/// Every instance requires the expected 64-hex [continuityId] anchored in the
/// installation's continuity store, and every reservation requires a 64-hex
/// [walletPubkey] and non-null 64-hex signed [requestId]. Reservations remain
/// keyed by `network:paymentHash` so switching wallets cannot pay the same
/// invoice twice, while preserving which wallet service pubkey and signed NWC
/// request ID were bound to the original attempt.
///
/// Reservations are permanent for the life of the file: there is no deletion,
/// automatic reset, retry, or migration from experimental v1/v2 files.
/// Symlinked paths and WAL/SHM sidecars fail closed. While pairing [continuityId]
/// with [ZapNwcJournalContinuity] detects missing/deleted files, wiped secure
/// storage, or swapped databases with a different continuity anchor, restoring
/// an older valid backup of the same file (or rolling back both stores together)
/// cannot be detected without platform hardware monotonic counters. Never log
/// payment hashes, request IDs, wallet pubkeys, or continuity anchors.
class ZapNwcAttemptJournal {
  ZapNwcAttemptJournal(this.path, {required this.continuityId});

  final String path;
  final String continuityId;
  bool _busy = false;

  static const maxEntries = 512;
  static const maxDatabaseBytes = 1048576;

  Future<ZapNwcJournalResult> initializeNew() async {
    if (!_hex.hasMatch(continuityId)) {
      return ZapNwcJournalResult.invalid;
    }
    if (_busy) return ZapNwcJournalResult.busy;
    _busy = true;
    try {
      return await compute(_initialize, (
        path: path,
        continuityId: continuityId.toLowerCase(),
      ));
    } catch (_) {
      return ZapNwcJournalResult.unavailable;
    } finally {
      _busy = false;
    }
  }

  /// Validates that [path] is an intact schema-v3 journal whose persisted
  /// `journal_meta.continuity_id` matches [continuityId].
  Future<ZapNwcJournalVerifyStatus> verify() async {
    if (!_hex.hasMatch(continuityId)) {
      return ZapNwcJournalVerifyStatus.invalid;
    }
    if (_busy) return ZapNwcJournalVerifyStatus.busy;
    _busy = true;
    try {
      return await compute(_verify, (
        path: path,
        continuityId: continuityId.toLowerCase(),
      ));
    } catch (_) {
      return ZapNwcJournalVerifyStatus.unavailable;
    } finally {
      _busy = false;
    }
  }

  Future<ZapNwcJournalResult> reserve({
    required ZapInvoiceNetwork network,
    required String paymentHash,
    required String walletPubkey,
    required String requestId,
  }) async {
    if (!_hex.hasMatch(continuityId) ||
        !_hex.hasMatch(paymentHash) ||
        !_hex.hasMatch(walletPubkey) ||
        !_hex.hasMatch(requestId)) {
      return ZapNwcJournalResult.invalid;
    }
    if (_busy) return ZapNwcJournalResult.busy;
    _busy = true;
    try {
      return await compute(_reserve, (
        path: path,
        continuityId: continuityId.toLowerCase(),
        key: '${network.name}:${paymentHash.toLowerCase()}',
        walletPubkey: walletPubkey.toLowerCase(),
        requestId: requestId.toLowerCase(),
      ));
    } catch (_) {
      // The worker may have committed even if its response cannot be observed.
      return ZapNwcJournalResult.unavailable;
    } finally {
      _busy = false;
    }
  }

  /// Read an existing correlation only. Not-found is NOT safe to retry: the
  /// store may have been restored from an older backup with the same anchor.
  Future<ZapNwcJournalLookup> lookup({
    required ZapInvoiceNetwork network,
    required String paymentHash,
  }) async {
    if (!_hex.hasMatch(continuityId) || !_hex.hasMatch(paymentHash)) {
      return const ZapNwcJournalLookup._(ZapNwcJournalLookupStatus.invalid);
    }
    if (_busy) {
      return const ZapNwcJournalLookup._(ZapNwcJournalLookupStatus.busy);
    }
    _busy = true;
    try {
      final result = await compute(_lookup, (
        path: path,
        continuityId: continuityId.toLowerCase(),
        key: '${network.name}:${paymentHash.toLowerCase()}',
      ));
      return ZapNwcJournalLookup._(
        result.status,
        walletPubkey: result.walletPubkey,
        requestId: result.requestId,
      );
    } catch (_) {
      return const ZapNwcJournalLookup._(ZapNwcJournalLookupStatus.unavailable);
    } finally {
      _busy = false;
    }
  }
}

const _applicationId = 1297758032;
const _version = 3;
const _attemptsSchema =
    'CREATE TABLE attempts (key TEXT PRIMARY KEY NOT NULL, wallet_pubkey TEXT NOT NULL, request_id TEXT NOT NULL UNIQUE) WITHOUT ROWID';
const _metaSchema =
    'CREATE TABLE journal_meta (singleton INTEGER PRIMARY KEY NOT NULL CHECK (singleton = 1), continuity_id TEXT NOT NULL) WITHOUT ROWID';
final _hex = RegExp(r'^[a-fA-F0-9]{64}$');
final _lowerHex = RegExp(r'^[a-f0-9]{64}$');

class _ContinuityMismatchException implements Exception {
  const _ContinuityMismatchException();
}

bool _validKey(String key) {
  final parts = key.split(':');
  return parts.length == 2 &&
      ZapInvoiceNetwork.values.any((n) => n.name == parts[0]) &&
      _lowerHex.hasMatch(parts[1]);
}

bool _hasDisallowedSidecars(String path) =>
    FileSystemEntity.typeSync('$path-wal', followLinks: false) !=
        FileSystemEntityType.notFound ||
    FileSystemEntity.typeSync('$path-shm', followLinks: false) !=
        FileSystemEntityType.notFound ||
    FileSystemEntity.typeSync('$path-journal', followLinks: false) ==
        FileSystemEntityType.link;

bool _checkRegularDatabaseFile(String path) {
  if (path.isEmpty || _hasDisallowedSidecars(path)) {
    return false;
  }
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    return false;
  }
  final parent = File(path).parent.path;
  if (FileSystemEntity.typeSync(parent, followLinks: false) !=
      FileSystemEntityType.directory) {
    return false;
  }
  final stat = File(path).statSync();
  return stat.type == FileSystemEntityType.file &&
      stat.size > 0 &&
      stat.size <= ZapNwcAttemptJournal.maxDatabaseBytes;
}

ZapNwcJournalResult _initialize(({String path, String continuityId}) input) {
  Database? db;
  try {
    if (!_lowerHex.hasMatch(input.continuityId)) {
      return ZapNwcJournalResult.invalid;
    }
    if (input.path.isEmpty ||
        _hasDisallowedSidecars(input.path) ||
        FileSystemEntity.typeSync(input.path, followLinks: false) !=
            FileSystemEntityType.notFound ||
        FileSystemEntity.typeSync(
              File(input.path).parent.path,
              followLinks: false,
            ) !=
            FileSystemEntityType.directory) {
      return ZapNwcJournalResult.unavailable;
    }
    // Load the native binding before creating a file. Interrupted initialization
    // can leave a file behind; callers must not erase or silently reset it.
    final binding = zapSqlite;
    if (binding.version.versionNumber <= 0) throw const FormatException();
    File(input.path).createSync(exclusive: true);
    db = binding.open(input.path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    db.execute('PRAGMA application_id = $_applicationId');
    db.execute('PRAGMA user_version = $_version');
    db.execute(_metaSchema);
    db.execute(_attemptsSchema);
    db.execute(
      'INSERT INTO journal_meta (singleton, continuity_id) VALUES (1, ?)',
      [input.continuityId],
    );
    db.execute('COMMIT');
    return ZapNwcJournalResult.created;
  } on SqliteException catch (error) {
    _rollback(db);
    return _sqliteFailure(error);
  } catch (_) {
    _rollback(db);
    return ZapNwcJournalResult.unavailable;
  } finally {
    db?.dispose();
  }
}

ZapNwcJournalVerifyStatus _verify(({String path, String continuityId}) input) {
  Database? db;
  try {
    if (!_lowerHex.hasMatch(input.continuityId)) {
      return ZapNwcJournalVerifyStatus.invalid;
    }
    if (!_checkRegularDatabaseFile(input.path)) {
      return ZapNwcJournalVerifyStatus.unavailable;
    }
    db = zapSqlite.open(input.path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    _validate(db, input.continuityId);
    db.execute('COMMIT');
    return ZapNwcJournalVerifyStatus.ok;
  } on _ContinuityMismatchException {
    _rollback(db);
    return ZapNwcJournalVerifyStatus.continuityMismatch;
  } on SqliteException catch (error) {
    _rollback(db);
    return error.resultCode == 5 || error.resultCode == 6
        ? ZapNwcJournalVerifyStatus.busy
        : ZapNwcJournalVerifyStatus.unavailable;
  } catch (_) {
    _rollback(db);
    return ZapNwcJournalVerifyStatus.unavailable;
  } finally {
    db?.dispose();
  }
}

ZapNwcJournalResult _reserve(
  ({
    String path,
    String continuityId,
    String key,
    String walletPubkey,
    String requestId,
  }) input,
) {
  Database? db;
  try {
    if (!_lowerHex.hasMatch(input.continuityId) ||
        !_validKey(input.key) ||
        !_lowerHex.hasMatch(input.walletPubkey) ||
        !_lowerHex.hasMatch(input.requestId)) {
      return ZapNwcJournalResult.invalid;
    }
    if (!_checkRegularDatabaseFile(input.path)) {
      return ZapNwcJournalResult.unavailable;
    }
    db = zapSqlite.open(input.path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    _validate(db, input.continuityId);
    final existing = db.select(
      'SELECT key FROM attempts WHERE key = ?',
      [input.key],
    );
    if (existing.isNotEmpty) {
      db.execute('COMMIT');
      return ZapNwcJournalResult.duplicate;
    }
    if (db.select(
      'SELECT key FROM attempts WHERE request_id = ?',
      [input.requestId],
    ).isNotEmpty) {
      db.execute('COMMIT');
      return ZapNwcJournalResult.requestConflict;
    }
    final count = db.select('SELECT count(*) AS n FROM attempts').single['n'];
    if (count is! int || count >= ZapNwcAttemptJournal.maxEntries) {
      db.execute('ROLLBACK');
      return ZapNwcJournalResult.full;
    }
    db.execute(
      'INSERT INTO attempts (key, wallet_pubkey, request_id) VALUES (?, ?, ?)',
      [input.key, input.walletPubkey, input.requestId],
    );
    db.execute('COMMIT');
    return ZapNwcJournalResult.reserved;
  } on SqliteException catch (error) {
    _rollback(db);
    return _sqliteFailure(error);
  } catch (_) {
    _rollback(db);
    return ZapNwcJournalResult.unavailable;
  } finally {
    db?.dispose();
  }
}

typedef _LookupResult = ({
  ZapNwcJournalLookupStatus status,
  String? walletPubkey,
  String? requestId,
});

_LookupResult _lookup(
  ({String path, String continuityId, String key}) input,
) {
  _LookupResult result(
    ZapNwcJournalLookupStatus status, {
    String? walletPubkey,
    String? requestId,
  }) =>
      (status: status, walletPubkey: walletPubkey, requestId: requestId);
  Database? db;
  try {
    if (!_lowerHex.hasMatch(input.continuityId) || !_validKey(input.key)) {
      return result(ZapNwcJournalLookupStatus.invalid);
    }
    if (!_checkRegularDatabaseFile(input.path)) {
      return result(ZapNwcJournalLookupStatus.unavailable);
    }
    db = zapSqlite.open(input.path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    _validate(db, input.continuityId);
    final rows = db.select(
      'SELECT wallet_pubkey, request_id FROM attempts WHERE key = ?',
      [input.key],
    );
    db.execute('COMMIT');
    if (rows.isEmpty) return result(ZapNwcJournalLookupStatus.notFound);
    final row = rows.single;
    final wallet = row['wallet_pubkey'] as String;
    final id = row['request_id'] as String;
    return result(
      ZapNwcJournalLookupStatus.found,
      walletPubkey: wallet,
      requestId: id,
    );
  } on SqliteException catch (error) {
    _rollback(db);
    return result(
      error.resultCode == 5 || error.resultCode == 6
          ? ZapNwcJournalLookupStatus.busy
          : ZapNwcJournalLookupStatus.unavailable,
    );
  } catch (_) {
    _rollback(db);
    return result(ZapNwcJournalLookupStatus.unavailable);
  } finally {
    db?.dispose();
  }
}

void _configure(Database db) {
  db.execute('PRAGMA busy_timeout = 0');
  db.execute('PRAGMA trusted_schema = OFF');
  if (db
          .select('PRAGMA journal_mode')
          .single
          .values
          .single
          .toString()
          .toLowerCase() !=
      'delete') {
    throw const FormatException();
  }
  db.execute('PRAGMA synchronous = EXTRA');
  if (db.select('PRAGMA synchronous').single.values.single != 3) {
    throw const FormatException();
  }
}

void _validate(Database db, String expectedContinuityId) {
  if (db.select('PRAGMA application_id').single.values.single !=
          _applicationId ||
      db.select('PRAGMA user_version').single.values.single != _version ||
      db.select('PRAGMA quick_check(1)').single.values.single != 'ok') {
    throw const FormatException();
  }
  final schema = db.select(
    "SELECT type, name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name ASC",
  );
  if (schema.length != 2 ||
      schema[0]['type'] != 'table' ||
      schema[0]['name'] != 'attempts' ||
      schema[0]['sql'] != _attemptsSchema ||
      schema[1]['type'] != 'table' ||
      schema[1]['name'] != 'journal_meta' ||
      schema[1]['sql'] != _metaSchema) {
    throw const FormatException();
  }
  final metaRows = db.select(
    'SELECT singleton, continuity_id FROM journal_meta LIMIT 2',
  );
  if (metaRows.length != 1) {
    throw const FormatException();
  }
  final singleton = metaRows.single['singleton'];
  final storedContinuityId = metaRows.single['continuity_id'];
  if (singleton != 1 ||
      storedContinuityId is! String ||
      !_lowerHex.hasMatch(storedContinuityId)) {
    throw const FormatException();
  }
  if (storedContinuityId != expectedContinuityId) {
    throw const _ContinuityMismatchException();
  }
  final rows = db.select(
    'SELECT key, wallet_pubkey, request_id FROM attempts LIMIT 513',
  );
  if (rows.length > ZapNwcAttemptJournal.maxEntries) {
    throw const FormatException();
  }
  final ids = <String>{};
  for (final row in rows) {
    final key = row['key'];
    final wallet = row['wallet_pubkey'];
    final id = row['request_id'];
    if (key is! String ||
        !_validKey(key) ||
        wallet is! String ||
        !_lowerHex.hasMatch(wallet) ||
        id is! String ||
        !_lowerHex.hasMatch(id) ||
        !ids.add(id)) {
      throw const FormatException();
    }
  }
}

void _rollback(Database? db) {
  try {
    db?.execute('ROLLBACK');
  } catch (_) {}
}

ZapNwcJournalResult _sqliteFailure(SqliteException error) =>
    error.resultCode == 5 || error.resultCode == 6
        ? ZapNwcJournalResult.busy
        : ZapNwcJournalResult.unavailable;
