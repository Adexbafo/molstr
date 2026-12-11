import 'dart:ffi';
import 'dart:io';

import 'package:sqlite3/open.dart' as sqlite_open;
import 'package:sqlite3/sqlite3.dart';

/// Minimum SQLite version (`3.37.0`) required for MolStr's journal invariants.
const int minimumZapSqliteVersionNumber = 3037000;

/// Fail-closed availability result for the native SQLite runtime.
enum ZapSqliteRuntimeStatus {
  /// Native SQLite loaded, meets [minimumZapSqliteVersionNumber], and passed an
  /// isolated in-memory schema/constraint/integrity self-check.
  ready,

  /// Native SQLite could not be loaded, is older than required, or failed the
  /// self-check. SQLite-backed payment journals must remain closed.
  unavailable,
}

/// The experimental replay store's SQLite binding. Each worker isolate calls
/// this before its first SQLite access.
///
/// Linux prefers a statically/plugin-registered `sqlite3_flutter_libs` symbol
/// and otherwise falls back to the distribution runtime SONAME
/// (`libsqlite3.so.0` then `libsqlite3.so`). Android requires `libsqlite3.so`
/// in the app's verified linker namespace (bundled APK `jniLibs`, such as via
/// `sqlite3_flutter_libs`) and deliberately disables `package:sqlite3`'s
/// `/proc/self/cmdline` -> `/data/data/<appId>/lib/libsqlite3.so` fallback.
Sqlite3 get zapSqlite {
  if (Platform.isLinux && !Platform.isAndroid) {
    sqlite_open.open.overrideFor(sqlite_open.OperatingSystem.linux, _openLinux);
  } else if (Platform.isAndroid) {
    sqlite_open.open
        .overrideFor(sqlite_open.OperatingSystem.android, _openAndroid);
  }
  return sqlite3;
}

DynamicLibrary _openLinux() {
  // Respect a SQLite library linked by sqlite3_flutter_libs, matching the
  // package's default behavior. Otherwise prefer the runtime SONAME shipped
  // by Linux distributions over the development-only unversioned symlink.
  final executable = DynamicLibrary.executable();
  if (executable
      .providesSymbol('sqlite3_flutter_libs_plugin_register_with_registrar')) {
    return executable;
  }
  return openLinuxSqliteFallback(DynamicLibrary.open);
}

DynamicLibrary _openAndroid() => openAndroidSqliteBundled(DynamicLibrary.open);

/// Isolated for testing; the callback is never provided by remote data.
DynamicLibrary openLinuxSqliteFallback(DynamicLibrary Function(String) load) {
  try {
    return load('libsqlite3.so.0');
  } on ArgumentError {
    return load('libsqlite3.so');
  }
}

/// Loads `libsqlite3.so` strictly from the Android app's verified native
/// library namespace, without falling back to `/proc/self/cmdline`,
/// `/data/data/...`, or `/system/lib*/libsqlite.so`.
DynamicLibrary openAndroidSqliteBundled(DynamicLibrary Function(String) load) =>
    load('libsqlite3.so');

/// Runs a non-throwing preflight check against the native SQLite binding.
///
/// Returns [ZapSqliteRuntimeStatus.ready] only when the native library loads,
/// reports at least [minVersionNumber], enforces `WITHOUT ROWID`, `CHECK`, and
/// primary-key uniqueness inside an `IMMEDIATE` transaction, and passes
/// `PRAGMA integrity_check(1)`. Any failure returns
/// [ZapSqliteRuntimeStatus.unavailable].
ZapSqliteRuntimeStatus probeZapSqliteRuntime({
  Sqlite3 Function()? openSqlite,
  int minVersionNumber = minimumZapSqliteVersionNumber,
}) {
  Database? db;
  try {
    final binding = (openSqlite ?? () => zapSqlite)();
    if (binding.version.versionNumber < minVersionNumber) {
      return ZapSqliteRuntimeStatus.unavailable;
    }
    db = binding.openInMemory();
    db.execute(
      'CREATE TABLE probe ('
      'k TEXT PRIMARY KEY NOT NULL CHECK(length(k) = 2)'
      ') WITHOUT ROWID',
    );
    db.execute('BEGIN IMMEDIATE');
    db.execute("INSERT INTO probe (k) VALUES ('ok')");
    db.execute('COMMIT');

    var rejectedDuplicate = false;
    try {
      db.execute("INSERT INTO probe (k) VALUES ('ok')");
    } on SqliteException {
      rejectedDuplicate = true;
    }
    if (!rejectedDuplicate) {
      return ZapSqliteRuntimeStatus.unavailable;
    }

    var rejectedCheck = false;
    try {
      db.execute("INSERT INTO probe (k) VALUES ('bad')");
    } on SqliteException {
      rejectedCheck = true;
    }
    if (!rejectedCheck) {
      return ZapSqliteRuntimeStatus.unavailable;
    }

    final check = db.select('PRAGMA integrity_check(1)');
    if (check.length != 1 || check.single.values.single != 'ok') {
      return ZapSqliteRuntimeStatus.unavailable;
    }
    return ZapSqliteRuntimeStatus.ready;
  } catch (_) {
    return ZapSqliteRuntimeStatus.unavailable;
  } finally {
    try {
      db?.dispose();
    } catch (_) {}
  }
}
