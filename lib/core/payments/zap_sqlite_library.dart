import 'dart:ffi';
import 'dart:io';

import 'package:sqlite3/open.dart' as sqlite_open;
import 'package:sqlite3/sqlite3.dart';

/// The experimental replay store's SQLite binding. Each worker isolate calls
/// this before its first SQLite access. Android and other platforms retain the
/// package's platform-specific loader. The application still needs a trusted,
/// compatible native SQLite library; no binary is bundled by this helper.
Sqlite3 get zapSqlite {
  if (Platform.isLinux && !Platform.isAndroid) {
    sqlite_open.open.overrideFor(sqlite_open.OperatingSystem.linux, _openLinux);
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

/// Isolated for testing; the callback is never provided by remote data.
DynamicLibrary openLinuxSqliteFallback(DynamicLibrary Function(String) load) {
  try {
    return load('libsqlite3.so.0');
  } on ArgumentError {
    return load('libsqlite3.so');
  }
}
