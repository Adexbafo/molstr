import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'zap_invoice_preflight.dart';
import 'zap_replay_identity.dart';
import 'zap_replay_journal.dart';
import 'zap_sqlite_library.dart';
import 'zap_verification_workflow.dart';

class ZapSqliteReplayResult {
  ZapSqliteReplayResult._(this.status, Map<String, ZapReplayDisposition> values)
      : decisions = Map.unmodifiable(values);
  final ZapReplayStatus status;

  /// Classification only; never use this map to compute or display a total.
  final Map<String, ZapReplayDisposition> decisions;
}

/// Experimental, isolated SQLite replay classification. A separate explicit
/// database lives in a trusted private directory. No automatic migration from
/// the old JSON journal, recreation, reset, eviction, or production wiring.
/// SQLite runs off the UI isolate. See the security status for limitations.
class ZapSqliteReplayStore {
  ZapSqliteReplayStore(this.path);
  final String path;
  bool _busy = false;
  static const maxEntries = 512;
  static const maxDatabaseBytes = 1048576;

  Future<ZapReplayStatus> initializeNew() async {
    if (_busy) return ZapReplayStatus.busy;
    _busy = true;
    try {
      return await compute(_initialize, path);
    } catch (_) {
      return ZapReplayStatus.unavailable;
    } finally {
      _busy = false;
    }
  }

  Future<ZapSqliteReplayResult> record(ZapAuthenticatedBatch batch) async {
    ZapSqliteReplayResult fail(ZapReplayStatus status) =>
        ZapSqliteReplayResult._(status, {});
    if (_busy) return fail(ZapReplayStatus.busy);
    _busy = true;
    try {
      final candidates = batch.currentCandidates();
      if (candidates == null || candidates.isEmpty || candidates.length > 64) {
        return fail(ZapReplayStatus.stale);
      }
      final groups = <String, Set<String>>{};
      for (final c in candidates) {
        final key = '${c.network.name}:${c.paymentHash}';
        (groups[key] ??= {}).add(zapReplayFingerprint(c));
      }
      if (batch.currentCandidates() == null) return fail(ZapReplayStatus.stale);
      final response = await compute(_record, (path: path, groups: groups));
      // The transaction might have committed even if freshness changed.
      if (batch.currentCandidates() == null) return fail(ZapReplayStatus.stale);
      return ZapSqliteReplayResult._(response.status, response.values);
    } catch (_) {
      return fail(ZapReplayStatus.unavailable);
    } finally {
      _busy = false;
    }
  }
}

const _applicationId = 1297769306;
const _version = 1;
const _schema =
    'CREATE TABLE replay (key TEXT PRIMARY KEY NOT NULL, fingerprint TEXT NOT NULL) WITHOUT ROWID';
final _hex = RegExp(r'^[0-9a-f]{64}$');

typedef _Request = ({String path, Map<String, Set<String>> groups});
typedef _Response = ({
  ZapReplayStatus status,
  Map<String, ZapReplayDisposition> values
});

ZapReplayStatus _initialize(String path) {
  Database? db;
  try {
    // Exclusive first creation distinguishes it from an existing/missing store.
    // An interrupted first creation may leave an unusable file: do not reset it.
    // A missing native library must not create a misleading empty database.
    final binding = zapSqlite;
    File(path).createSync(exclusive: true);
    db = binding.open(path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    db.execute('PRAGMA application_id = $_applicationId');
    db.execute('PRAGMA user_version = $_version');
    db.execute(_schema);
    db.execute('COMMIT');
    return ZapReplayStatus.applied;
  } on SqliteException catch (e) {
    try {
      db?.execute('ROLLBACK');
    } catch (_) {}
    return e.resultCode == 5 || e.resultCode == 6
        ? ZapReplayStatus.busy
        : ZapReplayStatus.unavailable;
  } catch (_) {
    try {
      db?.execute('ROLLBACK');
    } catch (_) {}
    return ZapReplayStatus.unavailable;
  } finally {
    db?.dispose();
  }
}

_Response _record(_Request request) {
  _Response failure(ZapReplayStatus status) => (status: status, values: {});
  Database? db;
  try {
    final file = File(request.path);
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file ||
        stat.size <= 0 ||
        stat.size > ZapSqliteReplayStore.maxDatabaseBytes) {
      return failure(ZapReplayStatus.unavailable);
    }
    db = zapSqlite.open(request.path, mode: OpenMode.readWrite);
    _configure(db);
    db.execute('BEGIN IMMEDIATE');
    _validate(db);
    final count =
        db.select('SELECT count(*) AS n FROM replay').first['n'] as int;
    var newCount = count;
    final decisions = <String, ZapReplayDisposition>{};
    for (final key in request.groups.keys.toList()..sort()) {
      if (!_validKey(key)) throw const FormatException();
      final incoming = request.groups[key]!;
      if (incoming.isEmpty || incoming.any((v) => !_hex.hasMatch(v))) {
        throw const FormatException();
      }
      final rows =
          db.select('SELECT fingerprint FROM replay WHERE key = ?', [key]);
      final old = rows.isEmpty ? null : rows.single['fingerprint'] as String;
      final String next;
      if (old == 'conflict' ||
          incoming.length != 1 ||
          (old != null && old != incoming.single)) {
        next = 'conflict';
        decisions[key] = ZapReplayDisposition.conflict;
      } else if (old == null) {
        next = incoming.single;
        decisions[key] = ZapReplayDisposition.firstSeen;
      } else {
        next = old;
        decisions[key] = ZapReplayDisposition.alreadySeen;
      }
      if (old == null && ++newCount > ZapSqliteReplayStore.maxEntries) {
        throw const FormatException();
      }
      db.execute(
          'INSERT OR REPLACE INTO replay (key, fingerprint) VALUES (?, ?)',
          [key, next]);
    }
    db.execute('COMMIT');
    return (status: ZapReplayStatus.applied, values: decisions);
  } on SqliteException catch (e) {
    try {
      db?.execute('ROLLBACK');
    } catch (_) {}
    return failure(e.resultCode == 5 || e.resultCode == 6
        ? ZapReplayStatus.busy
        : ZapReplayStatus.unavailable);
  } catch (_) {
    try {
      db?.execute('ROLLBACK');
    } catch (_) {}
    return failure(ZapReplayStatus.unavailable);
  } finally {
    db?.dispose();
  }
}

void _configure(Database db) {
  db.execute('PRAGMA busy_timeout = 0');
  db.execute('PRAGMA trusted_schema = OFF');
  final mode = db.select('PRAGMA journal_mode');
  if (mode.single.values.single.toString().toLowerCase() != 'delete') {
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
      schema.single['name'] != 'replay' ||
      schema.single['sql'] != _schema) {
    throw const FormatException();
  }
  final rows = db.select('SELECT key, fingerprint FROM replay LIMIT 513');
  if (rows.length > ZapSqliteReplayStore.maxEntries) {
    throw const FormatException();
  }
  for (final row in rows) {
    final key = row['key'];
    final fingerprint = row['fingerprint'];
    if (key is! String ||
        !_validKey(key) ||
        fingerprint is! String ||
        (fingerprint != 'conflict' && !_hex.hasMatch(fingerprint))) {
      throw const FormatException();
    }
  }
}

bool _validKey(String key) {
  final parts = key.split(':');
  return parts.length == 2 &&
      ZapInvoiceNetwork.values.any((v) => v.name == parts[0]) &&
      _hex.hasMatch(parts[1]);
}
