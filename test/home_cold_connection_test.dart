import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';

void main() {
  test(
      'cold handshake and response within phase budgets survive one Home request',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    final handlers = <Future<void>>[];
    var handshakes = 0;
    var feedRequests = 0;
    final note = NostrEvent.sign(
      privateKeyHex: '1' * 64,
      kind: 1,
      content: 'Cold relay fixture',
      tags: const [],
      createdAt: 1700000000,
    );
    final listener = server.listen((request) {
      final cold = handshakes++ == 0;
      handlers.add(() async {
        // Each phase is below the existing four-second budget. Together
        // they exceed the old six-second outer timeout on a cold socket.
        if (cold) {
          await Future<void>.delayed(const Duration(milliseconds: 3000));
        }
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((raw) async {
          final frame = jsonDecode(raw as String) as List;
          if (frame[0] != 'REQ') return;
          final filter = frame[2] as Map;
          if ((filter['kinds'] as List).contains(1)) {
            feedRequests++;
            socket.add(jsonEncode(['EVENT', frame[1], note.toJson()]));
            if (cold) {
              await Future<void>.delayed(const Duration(milliseconds: 3300));
            }
          }
          if (socket.readyState == WebSocket.open) {
            socket.add(jsonEncode(['EOSE', frame[1]]));
          }
        });
      }());
    });
    addTearDown(() async {
      for (final socket in sockets) {
        unawaited(socket.close());
      }
      await listener.cancel();
      await server.close(force: true);
      await Future.wait(handlers);
    });
    final url = 'ws://127.0.0.1:${server.port}';
    final service = RelayService();
    final cold = await service.fetchFeed([url]);
    // A second service represents a fresh page/session; no connection state
    // or automatic retry should be required by either request.
    final reopened = await RelayService().fetchFeed([url]);
    expect(cold.connectedRelays, [url]);
    expect(cold.failedRelays, isEmpty);
    expect(cold.notes.map((event) => event.id), [note.id]);
    expect(reopened.connectedRelays, [url]);
    expect(feedRequests, 2, reason: 'one feed REQ per explicit load; no retry');
  });

  test('unresponsive upgrade still fails within the original phase budget',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var upgrades = 0;
    final listener = server.listen((request) {
      // Deliberately do not complete the upgrade.
      upgrades++;
    });
    addTearDown(() async {
      await listener.cancel();
      await server.close(force: true);
    });
    final url = 'ws://127.0.0.1:${server.port}';
    final result = await RelayService()
        .fetchFeed([url]).timeout(const Duration(seconds: 7));
    expect(result.connectedRelays, isEmpty);
    expect(result.failedRelays, [url]);
    expect(upgrades, 1,
        reason: 'deadline correction must not introduce retries');
  });
}
