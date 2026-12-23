import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Relay {
  _Relay(this.server);
  final HttpServer server;
  final sockets = <WebSocket>[];
  final frames = <List<dynamic>>[];
  final requested = Completer<void>();
  final published = Completer<void>();
  final closed = Completer<void>();
  void Function(WebSocket, List<dynamic>)? onRequest;
  int connections = 0;
  String get url => 'ws://127.0.0.1:${server.port}';

  static Future<_Relay> start() async {
    final relay =
        _Relay(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    relay.server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      relay.connections++;
      relay.sockets.add(socket);
      socket.listen((raw) {
        final frame = jsonDecode(raw as String) as List<dynamic>;
        relay.frames.add(frame);
        if (frame.first == 'REQ') {
          if (!relay.requested.isCompleted) relay.requested.complete();
          relay.onRequest?.call(socket, frame);
        }
        if (frame.first == 'EVENT' && !relay.published.isCompleted) {
          relay.published.complete();
        }
      }, onDone: () {
        if (!relay.closed.isCompleted) relay.closed.complete();
      }, onError: (Object _) {
        if (!relay.closed.isCompleted) relay.closed.complete();
      });
    });
    return relay;
  }

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }
}

Future<void> _soon(Future<void> future) =>
    future.timeout(const Duration(seconds: 3));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  NwcConnection connection(List<String> relays, {String? wallet}) =>
      NwcConnection(
          walletPubkey: wallet ?? 'a' * 64, relays: relays, secret: 'b' * 64);

  test('parsed relay list is bounded and immutable', () {
    String uri(int count) => 'nostr+walletconnect://${'a' * 64}?'
        '${List.generate(count, (i) => 'relay=wss://r$i.example').join('&')}'
        '&secret=${'b' * 64}';
    final parsed = NwcConnection.parse(uri(8));
    expect(parsed.relays, hasLength(8));
    expect(
        () => parsed.relays.add('wss://other.example'), throwsUnsupportedError);
    expect(() => NwcConnection.parse(uri(9)), throwsFormatException);
  });

  test('read-only requests also bound direct-constructor relay fan-out',
      () async {
    final relay = await _Relay.start();
    addTearDown(relay.close);
    for (final relays in [
      <String>[],
      List.generate(9, (i) => '${relay.url}/$i')
    ]) {
      final control = NwcPublicationControl();
      await expectLater(
          walletGetInfo(
              connection: connection(relays),
              relayService: RelayService(),
              publicationControl: control),
          throwsArgumentError);
      expect(control.publicationAttempted, isFalse);
    }
    expect(relay.connections, 0);
  });

  test('pre-cancelled and reused probe controls start no sockets', () async {
    final relay = await _Relay.start();
    addTearDown(relay.close);
    final control = NwcPublicationControl()..cancel();
    for (var i = 0; i < 2; i++) {
      final result = await probeWalletInfo(
          connection: connection([relay.url]), publicationControl: control);
      expect(result.status, NwcInfoProbeStatus.cancelled);
    }
    expect(control.publicationAttempted, isFalse);
    expect(relay.connections, 0);
  });

  test('direct constructors cannot bypass probe relay/timeout bounds',
      () async {
    final relay = await _Relay.start();
    addTearDown(relay.close);
    for (final urls in [<String>[], List.filled(9, relay.url)]) {
      expect((await probeWalletInfo(connection: connection(urls))).status,
          NwcInfoProbeStatus.invalidInfoEvent);
    }
    for (final timeout in [Duration.zero, const Duration(minutes: 1)]) {
      expect(
          (await probeWalletInfo(
                  connection: connection([relay.url]), timeout: timeout))
              .status,
          NwcInfoProbeStatus.invalidInfoEvent);
    }
    expect(relay.connections, 0);
  });

  test('one deadline aborts an unfinished probe handshake', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final closed = Completer<void>();
    final sockets = <Socket>[];
    final listener = server.listen((socket) {
      sockets.add(socket);
      socket.listen((_) {}, onDone: () {
        if (!closed.isCompleted) closed.complete();
      }, onError: (Object _) {
        if (!closed.isCompleted) closed.complete();
      });
    });
    addTearDown(() async {
      for (final socket in sockets) {
        socket.destroy();
      }
      await listener.cancel();
      await server.close();
    });
    final control = NwcPublicationControl();
    final result = await probeWalletInfo(
            connection: connection(['ws://127.0.0.1:${server.port}']),
            timeout: const Duration(milliseconds: 200),
            publicationControl: control)
        .timeout(const Duration(seconds: 2));
    expect(result.status, NwcInfoProbeStatus.timedOut);
    await _soon(closed.future);
    expect(control.publicationAttempted, isFalse);
  });

  for (final trigger in ['cancel', 'route change']) {
    test('probe $trigger closes subscriptions without an encrypted request',
        () async {
      final relay = await _Relay.start();
      addTearDown(relay.close);
      final previous = HttpOverrides.current;
      SharedPreferences.setMockInitialValues({});
      final route =
          TorProxyService(preferences: await SharedPreferences.getInstance());
      if (trigger == 'route change') route.install();
      addTearDown(() {
        HttpOverrides.global = previous;
      });
      final control = NwcPublicationControl();
      final relays = <String>[relay.url];
      final run = probeWalletInfo(
          connection: connection(relays), publicationControl: control);
      await _soon(relay.requested.future);
      relays
          .add('ws://127.0.0.1:1'); // Frozen scope; no new relay is contacted.
      if (trigger == 'cancel') {
        control.cancel();
      } else {
        await route.save(enabled: true, host: '127.0.0.1', port: 9);
      }
      expect((await run.timeout(const Duration(seconds: 2))).status,
          NwcInfoProbeStatus.cancelled);
      await _soon(relay.closed.future);
      expect(relay.connections, 1);
      expect(relay.frames.where((frame) => frame.first == 'REQ'), hasLength(1));
      expect(relay.frames.where((frame) => frame.first == 'EVENT'), isEmpty);
      expect(control.publicationAttempted, isFalse);
      expect(
          (await probeWalletInfo(
                  connection: connection([relay.url]),
                  publicationControl: control))
              .status,
          NwcInfoProbeStatus.cancelled);
      expect(relay.connections, 1);
    });
  }

  test('matching signed service info is observed and the socket is retired',
      () async {
    final relay = await _Relay.start();
    addTearDown(relay.close);
    final info = NostrEvent.sign(
        privateKeyHex: 'a' * 64,
        kind: kNwcInfoKind,
        content: 'get_info pay_invoice');
    relay.onRequest = (socket, frame) {
      socket.add(jsonEncode(['EVENT', frame[1], info.toJson()]));
    };
    final result = await probeWalletInfo(
        connection: connection([relay.url], wallet: info.pubkey));
    expect(result.status, NwcInfoProbeStatus.found);
    expect(result.info, 'get_info pay_invoice');
    await _soon(relay.closed.future);
    expect(relay.frames.where((frame) => frame.first == 'EVENT'), isEmpty);
  });

  test('a quiet relay does not erase info observed before the shared deadline',
      () async {
    final answered = await _Relay.start();
    final quiet = await _Relay.start();
    addTearDown(answered.close);
    addTearDown(quiet.close);
    final info = NostrEvent.sign(
        privateKeyHex: 'a' * 64, kind: kNwcInfoKind, content: 'get_info');
    answered.onRequest = (socket, frame) {
      socket.add(jsonEncode(['EVENT', frame[1], info.toJson()]));
    };
    final result = await probeWalletInfo(
        connection: connection([answered.url, quiet.url], wallet: info.pubkey),
        timeout: const Duration(milliseconds: 200));
    expect(result.status, NwcInfoProbeStatus.found);
    expect(result.info, 'get_info');
    await _soon(answered.closed.future);
    await _soon(quiet.closed.future);
    expect(answered.connections + quiet.connections, 2);
  });

  for (final method in ['get_info', 'get_balance']) {
    test('$method wrapper cancellation closes an active subscription',
        () async {
      final relay = await _Relay.start();
      addTearDown(relay.close);
      relay.onRequest = (socket, frame) {
        socket.add(jsonEncode(['EOSE', frame[1]]));
      };
      final control = NwcPublicationControl();
      final con = connection([relay.url]);
      final run = method == 'get_info'
          ? walletGetInfo(
              connection: con,
              relayService: RelayService(),
              publicationControl: control)
          : walletGetBalance(
              connection: con,
              relayService: RelayService(),
              publicationControl: control);
      await _soon(relay.published.future);
      control.cancel();
      expect(await run.timeout(const Duration(seconds: 2)), isNull);
      await _soon(relay.closed.future);
      expect(
          relay.frames.where((frame) => frame.first == 'EVENT'), hasLength(1));
      expect(relay.connections, 1);
    });
  }
}
