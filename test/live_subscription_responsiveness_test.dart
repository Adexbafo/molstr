import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/ingress_limits.dart';
import 'package:molstr/core/nostr/live_subscription.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Public, disposable fixture key only. All events use the existing canonical
// signing/verification implementation; no production wallet or network.
late List<NostrEvent> _events;

class _Relay {
  _Relay(this.server);
  final HttpServer server;
  final sockets = <WebSocket>[];
  String get url => 'ws://127.0.0.1:${server.port}';

  static Future<_Relay> start(
      void Function(WebSocket socket, String subId) respond) async {
    final relay =
        _Relay(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    relay.server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      relay.sockets.add(socket);
      socket.listen((raw) {
        final frame = jsonDecode(raw as String) as List<dynamic>;
        if (frame[0] == 'REQ') respond(socket, frame[1] as String);
      }, onError: (_) {});
    });
    addTearDown(relay.close);
    return relay;
  }

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }
}

void _send(WebSocket socket, String subId, NostrEvent event) =>
    socket.add(jsonEncode(['EVENT', subId, event.toJson()]));

Future<void> _waitUntil(bool Function() ready) async {
  final done = Completer<void>();
  final timer = Timer.periodic(const Duration(milliseconds: 1), (timer) {
    if (ready()) {
      timer.cancel();
      done.complete();
    }
  });
  try {
    await done.future.timeout(const Duration(seconds: 8));
  } finally {
    timer.cancel();
  }
}

void main() {
  HttpOverrides? savedOverrides;
  setUpAll(() {
    _events = List.generate(
        8,
        (i) => NostrEvent.sign(
            privateKeyHex: '11' * 32,
            kind: 1,
            content: 'Disposable live fixture $i',
            createdAt: 1700000000 + i));
  });
  setUp(() {
    savedOverrides = HttpOverrides.current;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => HttpOverrides.global = savedOverrides);

  test('live verification preserves ordered authenticated burst delivery',
      () async {
    final relay = await _Relay.start((socket, subId) {
      for (final event in _events) {
        _send(socket, subId, event);
      }
      socket.add(jsonEncode(['CLOSED', subId, 'fixture complete']));
    });
    final received = <NostrEvent>[];
    final drained = Completer<void>();
    final live = LiveSubscription(
        relays: [
          relay.url
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (event, _) => received.add(event),
        onStatus: (_, status) {
          if (status == 'closed by relay' && !drained.isCompleted) {
            drained.complete();
          }
        });
    addTearDown(live.close);
    live.start();
    await drained.future.timeout(const Duration(seconds: 15));
    expect(received.map((event) => event.id), _events.map((event) => event.id));
    expect(live.hasPendingVerification, isFalse);
  });

  test(
      'invalid signature cannot poison deduplication of a later authentic event',
      () async {
    final relay = await _Relay.start((socket, subId) {
      socket.add(jsonEncode([
        'EVENT',
        subId,
        {..._events.first.toJson(), 'sig': '0' * 128}
      ]));
      _send(socket, subId, _events.first);
      _send(socket, subId, _events.first);
      socket.add(jsonEncode(['CLOSED', subId, 'fixture complete']));
    });
    final received = <NostrEvent>[];
    final drained = Completer<void>();
    final live = LiveSubscription(
        relays: [
          relay.url
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (event, _) => received.add(event),
        onStatus: (_, status) {
          if (status == 'closed by relay') drained.complete();
        });
    addTearDown(live.close);
    live.start();
    await drained.future.timeout(const Duration(seconds: 15));
    expect(received.map((event) => event.id), [_events.first.id]);
  });

  test(
      'malformed wrong-subscription oversized and invalid-ID frames stay rejected',
      () async {
    final relay = await _Relay.start((socket, subId) {
      socket.add('{');
      socket.add('x' * (IngressLimits.maxMessageLength + 1));
      _send(socket, 'wrong-subscription', _events.first);
      socket.add(jsonEncode([
        'EVENT',
        subId,
        {..._events.first.toJson(), 'id': '0' * 64}
      ]));
      socket.add(jsonEncode([
        'EVENT',
        subId,
        {
          ..._events.first.toJson(),
          'content': 'x' * (IngressLimits.maxEventContentLength + 1)
        }
      ]));
      _send(socket, subId, _events.last);
      socket.add(jsonEncode(['CLOSED', subId, 'fixture complete']));
    });
    final received = <NostrEvent>[];
    final drained = Completer<void>();
    final live = LiveSubscription(
        relays: [
          relay.url
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (event, _) => received.add(event),
        onStatus: (_, status) {
          if (status == 'closed by relay') drained.complete();
        });
    addTearDown(live.close);
    live.start();
    await drained.future.timeout(const Duration(seconds: 15));
    expect(received.map((event) => event.id), [_events.last.id]);
  });

  test('duplicate events across two relays are delivered once', () async {
    void respond(WebSocket socket, String subId) {
      _send(socket, subId, _events.first);
      socket.add(jsonEncode(['CLOSED', subId, 'fixture complete']));
    }

    final a = await _Relay.start(respond);
    final b = await _Relay.start(respond);
    final received = <NostrEvent>[];
    var closed = 0;
    final drained = Completer<void>();
    final live = LiveSubscription(
        relays: [
          a.url,
          b.url
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (event, _) => received.add(event),
        onStatus: (_, status) {
          if (status == 'closed by relay' && ++closed == 2) drained.complete();
        });
    addTearDown(live.close);
    live.start();
    await drained.future.timeout(const Duration(seconds: 15));
    expect(received.map((event) => event.id), [_events.first.id]);
  });

  test(
      'event loop can run while live verification is pending; close discards result',
      () async {
    final relay = await _Relay.start((socket, subId) {
      for (final event in _events) {
        _send(socket, subId, event);
      }
    });
    final received = <NostrEvent>[];
    final live = LiveSubscription(relays: [
      relay.url
    ], filter: const {
      'kinds': [1]
    }, onEvent: (event, _) => received.add(event));
    addTearDown(live.close);
    live.start();
    // A timer can observe the worker pending rather than being blocked by the
    // canonical verification call in the socket callback on this isolate.
    await _waitUntil(() => live.hasPendingVerification);
    live.close();
    await _waitUntil(() => !live.hasPendingVerification);
    expect(received, isEmpty);
    expect(live.isRunning, isFalse);
  });

  test('close then restart cannot give a retired socket result new authority',
      () async {
    var requests = 0;
    final relay = await _Relay.start((socket, subId) {
      final event = requests++ == 0 ? _events.first : _events.last;
      _send(socket, subId, event);
    });
    final received = <NostrEvent>[];
    final completed = Completer<void>();
    final live = LiveSubscription(
        relays: [
          relay.url
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (event, _) {
          received.add(event);
          if (!completed.isCompleted) completed.complete();
        });
    addTearDown(live.close);
    live.start();
    await _waitUntil(() => live.hasPendingVerification);
    live.close();
    live.start();
    await completed.future.timeout(const Duration(seconds: 15));
    await _waitUntil(() => !live.hasPendingVerification);
    expect(received.map((event) => event.id), [_events.last.id]);
  });

  test('routing change retires pending verification before reconnecting',
      () async {
    final prefs = await SharedPreferences.getInstance();
    final route = TorProxyService(preferences: prefs)..install();
    final relay = await _Relay.start((socket, subId) {
      _send(socket, subId, _events.first);
    });
    final received = <NostrEvent>[];
    final live = LiveSubscription(relays: [
      relay.url
    ], filter: const {
      'kinds': [1]
    }, onEvent: (event, _) => received.add(event));
    addTearDown(live.close);
    live.start();
    await _waitUntil(() => live.hasPendingVerification);
    // Unavailable local SOCKS endpoint is a fail-closed test fixture, not a
    // bypass of routing policy or a request to an external relay.
    final unavailable =
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = unavailable.port;
    await unavailable.close();
    await route.save(enabled: true, host: '127.0.0.1', port: port);
    await _waitUntil(() => !live.hasPendingVerification);
    expect(received, isEmpty);
  });

  test('observers closing on first event do not receive buffered later events',
      () async {
    final relay = await _Relay.start((socket, subId) {
      for (final event in _events) {
        _send(socket, subId, event);
      }
    });
    final received = <NostrEvent>[];
    final completed = Completer<void>();
    late LiveSubscription live;
    live = LiveSubscription(
        relays: [
          relay.url
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (event, _) {
          received.add(event);
          live.close();
          completed.complete();
        });
    addTearDown(live.close);
    live.start();
    await completed.future.timeout(const Duration(seconds: 15));
    await _waitUntil(() => !live.hasPendingVerification);
    expect(received.map((event) => event.id), [_events.first.id]);
  });

  test(
      'replacing the installed routing service discards an old worker completion',
      () async {
    final prefs = await SharedPreferences.getInstance();
    TorProxyService(preferences: prefs).install();
    final relay = await _Relay.start((socket, subId) {
      _send(socket, subId, _events.first);
    });
    final received = <NostrEvent>[];
    final live = LiveSubscription(relays: [
      relay.url
    ], filter: const {
      'kinds': [1]
    }, onEvent: (event, _) => received.add(event));
    addTearDown(live.close);
    live.start();
    await _waitUntil(() => live.hasPendingVerification);
    TorProxyService(preferences: prefs).install();
    await _waitUntil(() => !live.hasPendingVerification);
    expect(received, isEmpty);
  });

  test('an observer exception does not poison the verification queue',
      () async {
    final relay = await _Relay.start((socket, subId) {
      _send(socket, subId, _events.first);
      _send(socket, subId, _events.last);
      socket.add(jsonEncode(['CLOSED', subId, 'fixture complete']));
    });
    final received = <NostrEvent>[];
    final drained = Completer<void>();
    final live = LiveSubscription(
        relays: [
          relay.url
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (event, _) {
          received.add(event);
          if (event.id == _events.first.id) {
            throw StateError('fixture observer');
          }
        },
        onStatus: (_, status) {
          if (status == 'closed by relay') drained.complete();
        });
    addTearDown(live.close);
    live.start();
    await drained.future.timeout(const Duration(seconds: 15));
    expect(
        received.map((event) => event.id), [_events.first.id, _events.last.id]);
    expect(live.hasPendingVerification, isFalse);
  });
}
