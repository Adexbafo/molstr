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
  unavailable,
}

enum ZapNwcJournalLookupStatus {
  found,
  uncorrelated,
  notFound,
  invalid,
  busy,
  unavailable
}

/// An observation from the private journal, not proof that anything was sent.
class ZapNwcJournalLookup {
  const ZapNwcJournalLookup._(this.status, [this.requestId]);
  final ZapNwcJournalLookupStatus status;
  final String? requestId;
}

/// An experimental, isolated persistent reservation journal.
///
/// The caller must use a private, app-owned directory. This never publishes an
/// NWC request, handles no wallet credentials, does not authenticate an invoice
/// and is not wired to production. Reservations are permanent for the life of
/// this file: there is no deletion, automatic reset, retry, or status change.
/// A duplicate or ambiguous outcome must never trigger payment.
///
/// Explicit initialization is only for a genuinely new installation, never a
/// response to a missing/corrupt store. A restored older, deleted/recreated, or
/// tampered store cannot be detected; separate paths/devices do not coordinate.
/// An interrupted call may have committed before returning [unavailable]. A
/// reservation gives no evidence a request was sent or a payment was made.
/// The result is NOT authorization to pay. A real integration still needs
/// crash-safe publication, cross-instance ownership, request correlation,
/// reconciliation, privacy, recovery, rollback detection and device testing.
/// Hashes and request IDs reveal activity; store privately and never log them.
/// Schema v2 rejects the earlier experimental v1 file; there is no migration or
/// automatic reinitialization. A missing/null record is NOT permission to pay.
class ZapNwcAttemptJournal {
  ZapNwcAttemptJournal(this.path);
  final String path;
  bool _busy = false;
  static const maxEntries = 512;
  static const maxDatabaseBytes = 1048576;

  Future<ZapNwcJournalResult> initializeNew() async {
    if (_busy) return ZapNwcJournalResult.busy;
    _busy = true;
    try {
      return await compute(_initialize, path);
    } catch (_) {
      return ZapNwcJournalResult.unavailable;
    } finally {
      _busy = false;
    }
  }

  Future<ZapNwcJournalResult> reserve({
    required ZapInvoiceNetwork network,
    required String paymentHash,
    String? requestId,
  }) async {
    if (!_hex.hasMatch(paymentHash) ||
        (requestId != null && !_hex.hasMatch(requestId))) {
      return ZapNwcJournalResult.invalid;
    }
    if (_busy) return ZapNwcJournalResult.busy;
    _busy = true;
    try {
      return await compute(_reserve, (
        path: path,
        key: '${network.name}:${paymentHash.toLowerCase()}',
        requestId: requestId?.toLowerCase(),
      ));
    } catch (_) {
      // The worker may have committed even if its response cannot be observed.
      return ZapNwcJournalResult.unavailable;
    } finally {
      _busy = false;
    }
  }

  /// Read an existing correlation only. Not-found/uncorrelated are NOT safe
  /// to retry: the store may be incomplete or restored from an older backup.
  Future<ZapNwcJournalLookup> lookup({
    required ZapInvoiceNetwork network,
    required String paymentHash,
  }) async {
    if (!_hex.hasMatch(paymentHash)) {
      return const ZapNwcJournalLookup._(ZapNwcJournalLookupStatus.invalid);
    }
    if (_busy) {
      return const ZapNwcJournalLookup._(ZapNwcJournalLookupStatus.busy);
    }
    _busy = true;
    try {
      final result = await compute(_lookup, (
        path: path,
        key: '${network.name}:${paymentHash.toLowerCase()}',
      ));
      return ZapNwcJournalLookup._(result.status, result.requestId);
    } catch (_) {
      return const ZapNwcJournalLookup._(ZapNwcJournalLookupStatus.unavailable);
    } finally {
      _busy = false;
    }
  }
}

const _applicationId = 1297758032;
const _version = 2;
const _schema =
    'CREATE TABLE attempts (key TEXT PRIMARY KEY NOT NULL, request_id TEXT) WITHOUT ROWID';
final _hex = RegExp(r'^[a-fA-F0-9]{64}$');
final _lowerHex = RegExp(r'^[a-f0-9]{64}$');

bool _validKey(String key) {
  final parts = key.split(':');
  return parts.length == 2 &&
      ZapInvoiceNetwork.values.any((n) => n.name == parts[0]) &&
      _lowerHex.hasMatch(parts[1]);
}

ZapNwcJournalResult _initialize(String path) {
  Database? db;
  try {
    // Load the native binding before creating a file. Interrupted initialization
    // can leave a file behind; callers must not erase or silently reset it.
    final binding = zapSqlite;
    // Access a native symbol before creating anything: the package can load
    // lazily, so merely obtaining its Dart wrapper is not sufficient.
    if (binding.version.versionNumber <= 0) throw const FormatException();
    File(path).createSync(exclusive: true);
    db = binding.open(path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    db.execute('PRAGMA application_id = $_applicationId');
    db.execute('PRAGMA user_version = $_version');
    db.execute(_schema);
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

ZapNwcJournalResult _reserve(
    ({String path, String key, String? requestId}) input) {
  Database? db;
  try {
    if (!_validKey(input.key) ||
        (input.requestId != null && !_lowerHex.hasMatch(input.requestId!))) {
      return ZapNwcJournalResult.invalid;
    }
    final stat = File(input.path).statSync();
    if (stat.type != FileSystemEntityType.file ||
        stat.size <= 0 ||
        stat.size > ZapNwcAttemptJournal.maxDatabaseBytes) {
      return ZapNwcJournalResult.unavailable;
    }
    db = zapSqlite.open(input.path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    _validate(db);
    final existing =
        db.select('SELECT key FROM attempts WHERE key = ?', [input.key]);
    if (existing.isNotEmpty) {
      db.execute('COMMIT');
      return ZapNwcJournalResult.duplicate;
    }
    if (input.requestId != null &&
        db.select('SELECT key FROM attempts WHERE request_id = ?',
            [input.requestId]).isNotEmpty) {
      db.execute('COMMIT');
      return ZapNwcJournalResult.requestConflict;
    }
    final count = db.select('SELECT count(*) AS n FROM attempts').single['n'];
    if (count is! int || count >= ZapNwcAttemptJournal.maxEntries) {
      db.execute('ROLLBACK');
      return ZapNwcJournalResult.full;
    }
    db.execute('INSERT INTO attempts (key, request_id) VALUES (?, ?)',
        [input.key, input.requestId]);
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

typedef _LookupResult = ({ZapNwcJournalLookupStatus status, String? requestId});

_LookupResult _lookup(({String path, String key}) input) {
  _LookupResult result(ZapNwcJournalLookupStatus status, [String? id]) =>
      (status: status, requestId: id);
  Database? db;
  try {
    if (!_validKey(input.key)) return result(ZapNwcJournalLookupStatus.invalid);
    final stat = File(input.path).statSync();
    if (stat.type != FileSystemEntityType.file ||
        stat.size <= 0 ||
        stat.size > ZapNwcAttemptJournal.maxDatabaseBytes) {
      return result(ZapNwcJournalLookupStatus.unavailable);
    }
    db = zapSqlite.open(input.path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    _validate(db);
    final rows =
        db.select('SELECT request_id FROM attempts WHERE key = ?', [input.key]);
    db.execute('COMMIT');
    if (rows.isEmpty) return result(ZapNwcJournalLookupStatus.notFound);
    final id = rows.single['request_id'];
    return id == null
        ? result(ZapNwcJournalLookupStatus.uncorrelated)
        : result(ZapNwcJournalLookupStatus.found, id as String);
  } on SqliteException catch (error) {
    _rollback(db);
    return result(error.resultCode == 5 || error.resultCode == 6
        ? ZapNwcJournalLookupStatus.busy
        : ZapNwcJournalLookupStatus.unavailable);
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

void _validate(Database db) {
  if (db.select('PRAGMA application_id').single.values.single !=
          _applicationId ||
      db.select('PRAGMA user_version').single.values.single != _version ||
      db.select('PRAGMA quick_check(1)').single.values.single != 'ok') {
    throw const FormatException();
  }
  final schema = db.select(
      "SELECT type, name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'");
  if (schema.length != 1 ||
      schema.single['type'] != 'table' ||
      schema.single['name'] != 'attempts' ||
      schema.single['sql'] != _schema) {
    throw const FormatException();
  }
  final rows = db.select('SELECT key, request_id FROM attempts LIMIT 513');
  if (rows.length > ZapNwcAttemptJournal.maxEntries) {
    throw const FormatException();
  }
  final ids = <String>{};
  for (final row in rows) {
    final key = row['key'];
    final id = row['request_id'];
    if (key is! String ||
        !_validKey(key) ||
        (id != null &&
            (id is! String || !_lowerHex.hasMatch(id) || !ids.add(id)))) {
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
