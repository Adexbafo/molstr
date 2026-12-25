import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<String> relay(List<Map<String, dynamic>> events,
      {bool eose = true}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    addTearDown(() async {
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      socket.listen((raw) {
        final message = jsonDecode(raw as String) as List;
        if (message[0] != 'REQ') return;
        expect((message[2] as Map)['limit'], 24);
        for (final event in events) {
          socket.add(jsonEncode(['EVENT', message[1], event]));
        }
        if (eose) socket.add(jsonEncode(['EOSE', message[1]]));
      });
    });
    return 'ws://127.0.0.1:${server.port}';
  }

  test(
      'Discover bounds signature work and retained results even when relays ignore limits/EOSE',
      () async {
    final events = [
      for (var i = 0; i < 75; i++)
        NostrEvent.sign(
                privateKeyHex: '1a' * 32,
                kind: 1,
                content: '#nostr sample $i',
                createdAt: 1700000000 + i)
            .toJson()
    ];
    final urls = [
      for (var i = 0; i < 3; i++)
        await relay(events.sublist(i * 25, (i + 1) * 25), eose: false)
    ];
    final result = await RelayService().queryTrendingEvents(urls);
    expect(result.respondingRelays, 3);
    expect(result.events, hasLength(48));
    expect(result.events.every((event) => event.verify()), isTrue);
  });

  test('forged copy with a genuine ID never inherits signature verification',
      () async {
    final genuine = NostrEvent.sign(
        privateKeyHex: '1a' * 32,
        kind: 1,
        content: '#genuine',
        createdAt: 1700000000);
    final forged = {...genuine.toJson(), 'content': '#forged'};
    final url = await relay([forged, genuine.toJson(), genuine.toJson()]);
    final result = await RelayService().queryTrendingEvents([url]);
    expect(result.events, hasLength(1));
    expect(result.events.single.content, '#genuine');
  });
}
