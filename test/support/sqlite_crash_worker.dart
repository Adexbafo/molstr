import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';

// Invoked by the integration test as a subprocess, then killed before COMMIT.
Future<void> main(List<String> args) async {
  final db = zapSqlite.open(args.single, mode: OpenMode.readWrite);
  db.execute('PRAGMA synchronous = EXTRA');
  db.execute('BEGIN IMMEDIATE');
  db.execute("UPDATE replay SET fingerprint = 'conflict'");
  stdout.writeln('uncommitted');
  await stdout.flush();
  await stdin.transform(utf8.decoder).first;
  db.execute('COMMIT');
  db.dispose();
}
