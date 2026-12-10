import 'dart:convert';
import 'dart:io';

import 'package:molstr/core/payments/zap_sqlite_library.dart';
import 'package:sqlite3/sqlite3.dart';

// Test-only child: parent kills this process before the transaction commits.
Future<void> main(List<String> args) async {
  final db = zapSqlite.open(args.single, mode: OpenMode.readWrite);
  db.execute('PRAGMA synchronous = EXTRA');
  db.execute('BEGIN IMMEDIATE');
  db.execute('INSERT INTO attempts (key) VALUES (?)', ['bitcoin:${'bb' * 32}']);
  stdout.writeln('uncommitted');
  await stdout.flush();
  await stdin.transform(utf8.decoder).first;
  db.execute('COMMIT');
  db.dispose();
}
