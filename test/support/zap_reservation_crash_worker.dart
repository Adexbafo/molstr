import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:molstr/core/payments/zap_sqlite_library.dart';
import 'package:sqlite3/sqlite3.dart';

// A deliberately small standalone test worker. It uses SQLite directly and a
// toy WebSocket protocol, NOT ZapNwcAttemptJournal.reserve or NWC transport.
// It binds its own IPv4 loopback server; it has no real invoice or wallet.
const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
const _walletPubkey =
    '9999999999999999999999999999999999999999999999999999999999999999';
const _requestId =
    '1212121212121212121212121212121212121212121212121212121212121212';
const _modes = {
  'before-reservation',
  'during-reservation',
  'after-reservation',
  'subscribed',
  'published',
  'response',
};

Future<void> signal(String value) async {
  stdout.writeln(value);
  await stdout.flush();
}

Future<void> pause(String mode) async {
  // An unresolved Future alone does not keep a standalone Dart VM alive.
  // Keep this intentional crash boundary live until the parent kills us,
  // including checkpoints before any loopback server/socket exists.
  final keepAlive = Timer.periodic(const Duration(seconds: 1), (_) {});
  try {
    await signal('ZAP_RECOVERY_READY:$mode');
    await Completer<void>().future;
  } finally {
    keepAlive.cancel();
  }
}

Future<void> main(List<String> args) async {
  if (args.length != 2 || !_modes.contains(args[1])) {
    exitCode = 2;
    return;
  }
  final path = args[0];
  final mode = args[1];
  final db = zapSqlite.open(path, mode: OpenMode.readWrite);
  db.execute('PRAGMA synchronous = EXTRA');
  if (mode == 'before-reservation') await pause(mode);
  db.execute('BEGIN IMMEDIATE');
  db.execute(
    'INSERT INTO attempts (key, wallet_pubkey, request_id) VALUES (?, ?, ?)',
    ['bitcoin:$_hash', _walletPubkey, _requestId],
  );
  if (mode == 'during-reservation') await pause(mode);
  db.execute('COMMIT');
  db.dispose();
  if (mode == 'after-reservation') await pause(mode);

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((httpRequest) async {
    final socket = await WebSocketTransformer.upgrade(httpRequest);
    socket.listen((raw) async {
      final frame = jsonDecode(raw as String) as List<dynamic>;
      if (frame.first == 'SUBSCRIBE') {
        if (mode == 'subscribed') {
          await pause(mode);
        } else {
          socket.add(jsonEncode(['READY']));
        }
      } else if (frame.first == 'PUBLISH') {
        await signal('ZAP_RECOVERY_FAKE_EVENT');
        if (mode == 'published') {
          await pause(mode);
        } else if (mode == 'response') {
          socket.add(jsonEncode(['FAKE_RESPONSE']));
        }
      }
    });
  });
  // This can only connect to the fake server created just above in this worker.
  final client = await WebSocket.connect('ws://127.0.0.1:${server.port}');
  client.listen((raw) async {
    final frame = jsonDecode(raw as String) as List<dynamic>;
    if (frame.first == 'READY') {
      client.add(jsonEncode(['PUBLISH', _requestId]));
    } else if (frame.first == 'FAKE_RESPONSE' && mode == 'response') {
      await pause(mode);
    }
  });
  client.add(jsonEncode(['SUBSCRIBE']));
  await Completer<void>().future;
}
