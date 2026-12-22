import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';

// Disposable fixture key and loopback only. Use the unchanged canonical
// signing/verification implementation; never a public relay or real account.
final _mention = NostrEvent.sign(
    privateKeyHex: '2' * 64,
    kind: 1,
    content: 'Disposable history notification',
    tags: [
      ['p', '1' * 64]
    ],
    createdAt: 1700000000);
final _filter = <String, dynamic>{
  'kinds': [1, 3, 6, 7, 1018],
  '#p': ['1' * 64],
  'limit': 100,
};

class _Relay {
  _Relay(this.server);
  final HttpServer server;
  final sockets = <WebSocket>[];
  final handlers = <Future<void>>[];
  final requests = <List<dynamic>>[];
  final responses = <Future<void>>[];
  int upgrades = 0;
  String get url => 'ws://127.0.0.1:${server.port}';

  static Future<_Relay> start({
    Duration handshake = Duration.zero,
    Duration collection = Duration.zero,
    bool completeUpgrade = true,
    bool sendEose = true,
    Map<String, dynamic>? event,
  }) async {
    final relay =
        _Relay(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    relay.server.listen((request) {
      relay.upgrades++;
      if (!completeUpgrade) return;
      relay.handlers.add(() async {
        if (handshake > Duration.zero) await Future<void>.delayed(handshake);
        final socket = await WebSocketTransformer.upgrade(request);
        relay.sockets.add(socket);
        socket.listen((raw) {
          final frame = jsonDecode(raw as String) as List<dynamic>;
          if (frame[0] != 'REQ') return;
          relay.requests.add(frame);
          relay.responses.add(() async {
            socket.add(
                jsonEncode(['EVENT', frame[1], event ?? _mention.toJson()]));
            if (collection > Duration.zero) {
              await Future<void>.delayed(collection);
            }
            if (sendEose && socket.readyState == WebSocket.open) {
              socket.add(jsonEncode(['EOSE', frame[1]]));
            }
          }());
        }, onError: (_) {});
      }());
    });
    addTearDown(relay.close);
    return relay;
  }

  Future<void> close() async {
    for (final socket in sockets) {
      unawaited(socket.close());
    }
    await server.close(force: true);
    await Future.wait(handlers);
    await Future.wait(responses);
  }
}

void main() {
  for (final multi in [false, true]) {
    test(
        'cold notification ${multi ? 'multi-filter' : 'single-filter'} query '
        'retains verified history within both phase budgets', () async {
      final relay = await _Relay.start(
        handshake: const Duration(milliseconds: 3000),
        collection: const Duration(milliseconds: 3300),
      );
      final service = RelayService();
      // Each phase fits its original 4s limit; together they exceed the old
      // outer 6s deadline. No second request or manual refresh should be needed.
      final result = await (multi
              ? service.queryEventsMulti([
                  _filter,
                  {
                    'kinds': [7],
                    '#p': ['1' * 64],
                    'limit': 10,
                  }
                ], [
                  relay.url
                ])
              : service.queryEvents(_filter, [relay.url]))
          .timeout(const Duration(seconds: 11));
      expect(result.reachedRelay, isTrue);
      expect(result.respondingRelays, 1);
      expect(result.events.map((event) => event.id), [_mention.id]);
      expect(relay.upgrades, 1);
      expect(relay.requests, hasLength(1), reason: 'no implicit retry/refresh');
      final sentFilters = relay.requests.single.skip(2).toList();
      expect(sentFilters, hasLength(multi ? 2 : 1));
      expect(sentFilters.first, _filter);
    });
  }

  test('unresponsive query upgrade still fails at the original phase limit',
      () async {
    final relay = await _Relay.start(completeUpgrade: false);
    final result = await RelayService()
        .queryEvents(_filter, [relay.url]).timeout(const Duration(seconds: 7));
    expect(result.reachedRelay, isFalse);
    expect(result.events, isEmpty);
    expect(relay.upgrades, 1);
    expect(relay.requests, isEmpty);
  });

  test('missing EOSE remains bounded and retains already verified activity',
      () async {
    final relay = await _Relay.start(sendEose: false);
    final result = await RelayService()
        .queryEvents(_filter, [relay.url]).timeout(const Duration(seconds: 7));
    expect(result.reachedRelay, isTrue);
    expect(result.events.map((event) => event.id), [_mention.id]);
    expect(relay.requests, hasLength(1));
  });

  test('query deadline correction does not admit tampered event content',
      () async {
    final relay = await _Relay.start(event: {
      ..._mention.toJson(),
      'content': 'Untrusted modified payload',
    });
    final result = await RelayService().queryEvents(_filter, [relay.url]);
    expect(result.reachedRelay, isTrue);
    expect(result.events, isEmpty);
    expect(relay.requests, hasLength(1));
  });
}
