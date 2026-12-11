import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Tor proxy defaults to disabled on the local SOCKS5 endpoint', () async {
    final preferences = await SharedPreferences.getInstance();
    final service = TorProxyService(preferences: preferences);

    expect(service.config.enabled, isFalse);
    expect(service.config.host, '127.0.0.1');
    expect(service.config.port, 9050);
  });

  test('Test connection validates a SOCKS5 no-auth handshake', () async {
    final preferences = await SharedPreferences.getInstance();
    final service = TorProxyService(preferences: preferences);
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final acceptedHandshake = Completer<void>();

    proxy.listen((socket) {
      socket.listen((data) {
        if (data.length >= 3 &&
            data[0] == 0x05 &&
            data[1] == 0x01 &&
            data[2] == 0x00) {
          socket.add(const [0x05, 0x00]);
          acceptedHandshake.complete();
        }
      });
    });

    addTearDown(proxy.close);
    await service.testConnection(host: '127.0.0.1', port: proxy.port);
    await acceptedHandshake.future.timeout(const Duration(seconds: 2));
  });

  test('HTTP requests are tunneled through the configured SOCKS5 proxy',
      () async {
    final preferences = await SharedPreferences.getInstance();
    final service = TorProxyService(preferences: preferences);
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var originRequests = 0;
    origin.listen((request) {
      originRequests++;
      request.response.write('through SOCKS5');
      request.response.close();
    });

    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final connectedTarget = Completer<String>();
    proxy.listen((socket) {
      unawaited(_handleSocksConnection(socket, connectedTarget));
    });
    addTearDown(proxy.close);
    addTearDown(origin.close);

    await service.save(
      enabled: true,
      host: '127.0.0.1',
      port: proxy.port,
    );

    final body = await HttpOverrides.runWithHttpOverrides(() async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:${origin.port}/'),
        );
        final response = await request.close();
        return await response.transform(utf8.decoder).join();
      } finally {
        client.close(force: true);
      }
    }, service.httpOverrides);

    expect(body, 'through SOCKS5');
    expect(await connectedTarget.future, '127.0.0.1');
    expect(originRequests, 1);
  });

  test('WebSockets connect normally while the Tor proxy is disabled', () async {
    final preferences = await SharedPreferences.getInstance();
    final service = TorProxyService(preferences: preferences);
    final previousOverrides = HttpOverrides.current;
    service.install();
    addTearDown(() => HttpOverrides.global = previousOverrides);
    final server = await _startWebSocketEchoServer();
    addTearDown(server.close);

    final response = await _echoWebSocket(
      Uri.parse('ws://127.0.0.1:${server.port}/'),
      service,
    );

    expect(response, 'ping');
  });

  test('WebSockets are tunneled through the configured SOCKS5 proxy', () async {
    final preferences = await SharedPreferences.getInstance();
    final service = TorProxyService(preferences: preferences);
    final previousOverrides = HttpOverrides.current;
    service.install();
    addTearDown(() => HttpOverrides.global = previousOverrides);
    final server = await _startWebSocketEchoServer();
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final connectedTarget = Completer<String>();
    proxy.listen((socket) {
      unawaited(_handleSocksConnection(socket, connectedTarget));
    });
    addTearDown(proxy.close);
    addTearDown(server.close);

    await service.save(
      enabled: true,
      host: '127.0.0.1',
      port: proxy.port,
    );
    final response = await _echoWebSocket(
      Uri.parse('ws://127.0.0.1:${server.port}/'),
      service,
    );

    expect(response, 'ping');
    expect(await connectedTarget.future, '127.0.0.1');
  });

  test('SOCKS WebSocket requests use default and explicit destination ports',
      () async {
    expect(await _captureSocksPort('wss://example.test/path?x=1'), 443);
    expect(await _captureSocksPort('ws://example.test/path'), 80);
    expect(await _captureSocksPort('wss://example.test:8443/path'), 8443);
    expect(await _captureSocksPort('ws://example.test:8080/path'), 8080);
  });

  test('enabled proxy fails closed when the SOCKS5 endpoint is unavailable',
      () async {
    final preferences = await SharedPreferences.getInstance();
    final service = TorProxyService(preferences: preferences);
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin.listen((request) {
      request.response.write('direct connection');
      request.response.close();
    });
    final unavailableProxy = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final proxyPort = unavailableProxy.port;
    await unavailableProxy.close();
    addTearDown(origin.close);

    await service.save(
      enabled: true,
      host: '127.0.0.1',
      port: proxyPort,
    );

    await expectLater(
      HttpOverrides.runWithHttpOverrides(() async {
        final client = HttpClient();
        try {
          final request = await client.getUrl(
            Uri.parse('http://127.0.0.1:${origin.port}/'),
          );
          final response = await request.close();
          await response.drain<void>();
        } finally {
          client.close(force: true);
        }
      }, service.httpOverrides),
      throwsA(isA<SocketException>()),
    );
  });

  test('enabled proxy rejects malformed hosts and ports', () {
    expect(
      () => TorProxyConfig.validate(
        enabled: true,
        host: 'not a host',
        port: 9050,
      ),
      throwsFormatException,
    );
    expect(
      () => TorProxyConfig.validate(
        enabled: true,
        host: '127.0.0.1',
        port: 65536,
      ),
      throwsFormatException,
    );
  });

  test(
    'connectCancellableWebSocket routes via TorProxyService without global HttpOverrides and aborts stalled upgrades',
    () async {
      final preferences = await SharedPreferences.getInstance();
      final service = TorProxyService(preferences: preferences);
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = Completer<void>();
      final closed = Completer<void>();
      proxy.listen((socket) {
        socket.listen(
          (data) {
            if (data.length >= 3 &&
                data[0] == 5 &&
                data[1] == 1 &&
                data[2] == 0 &&
                !accepted.isCompleted) {
              accepted.complete();
              // Deliberately stall inside SOCKS5 handshake to verify abort().
            }
          },
          onDone: () {
            if (!closed.isCompleted) closed.complete();
            socket.destroy();
          },
          onError: (Object _) {
            if (!closed.isCompleted) closed.complete();
            socket.destroy();
          },
        );
      });
      addTearDown(proxy.close);

      await service.save(
        enabled: true,
        host: '127.0.0.1',
        port: proxy.port,
      );
      final routed = service.connectCancellableWebSocket(
        Uri.parse('wss://example.test/ws'),
      );
      final readyDone = routed.channel.ready.then<bool>(
        (_) => true,
        onError: (Object _) => false,
      );
      await accepted.future.timeout(const Duration(seconds: 3));
      routed.abort();
      expect(await readyDone.timeout(const Duration(seconds: 2)), isFalse);
      await closed.future.timeout(const Duration(seconds: 2));
    },
  );
}

Future<HttpServer> _startWebSocketEchoServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    socket.listen(socket.add);
  });
  return server;
}

Future<Object?> _echoWebSocket(Uri uri, TorProxyService service) {
  return HttpOverrides.runWithHttpOverrides(() async {
    final channel = TorProxyService.connectInstalledWebSocket(uri);
    try {
      await channel.ready.timeout(const Duration(seconds: 5));
      channel.sink.add('ping');
      return await channel.stream.first.timeout(const Duration(seconds: 5));
    } finally {
      unawaited(
        channel.sink.close().timeout(const Duration(seconds: 1)).catchError(
              (Object _) {},
            ),
      );
    }
  }, service.httpOverrides);
}

Future<void> _handleSocksConnection(
  Socket client,
  Completer<String> connectedTarget,
) async {
  final reader = _SocksTestReader(client);
  Socket? destination;
  try {
    final greeting = await reader.read(3);
    if (greeting[0] != 0x05 || greeting[1] != 0x01 || greeting[2] != 0x00) {
      throw const SocketException('Unexpected SOCKS5 greeting.');
    }
    client.add(const [0x05, 0x00]);
    await client.flush();

    final request = await reader.read(4);
    if (request[0] != 0x05 || request[1] != 0x01 || request[2] != 0x00) {
      throw const SocketException('Unexpected SOCKS5 connect request.');
    }

    final String host;
    if (request[3] == 0x01) {
      host = (await reader.read(4)).join('.');
    } else if (request[3] == 0x03) {
      final length = (await reader.read(1))[0];
      host = utf8.decode(await reader.read(length));
    } else {
      throw const SocketException('Unexpected SOCKS5 address type.');
    }
    final portBytes = await reader.read(2);
    final port = (portBytes[0] << 8) | portBytes[1];

    destination = await Socket.connect(host, port);
    connectedTarget.complete(host);
    client.add(const [0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]);
    await client.flush();

    destination.listen(
      client.add,
      onDone: client.destroy,
      onError: (Object _) => client.destroy(),
    );
    while (await reader.moveNext()) {
      destination.add(reader.current);
    }
    await destination.close();
  } catch (error, stackTrace) {
    if (!connectedTarget.isCompleted) {
      connectedTarget.completeError(error, stackTrace);
    }
    destination?.destroy();
    client.destroy();
  } finally {
    await reader.cancel();
  }
}

class _SocksTestReader {
  _SocksTestReader(Socket socket) : _iterator = StreamIterator(socket);

  final StreamIterator<List<int>> _iterator;
  final List<int> _buffer = [];
  List<int> _current = const [];

  List<int> get current => _current;

  Future<List<int>> read(int length) async {
    while (_buffer.length < length) {
      if (!await _iterator.moveNext()) {
        throw const SocketException('SOCKS5 peer closed the connection.');
      }
      _buffer.addAll(_iterator.current);
    }
    final result = _buffer.take(length).toList();
    _buffer.removeRange(0, length);
    return result;
  }

  Future<bool> moveNext() async {
    if (_buffer.isNotEmpty) {
      _current = List<int>.from(_buffer);
      _buffer.clear();
      return true;
    }
    if (!await _iterator.moveNext()) return false;
    _current = _iterator.current;
    return true;
  }

  Future<void> cancel() => _iterator.cancel();
}

/// A local SOCKS5 peer records the requested port and rejects the connection.
/// It never connects to a remote host, so this test works without Tor/network.
Future<int> _captureSocksPort(String url) async {
  final preferences = await SharedPreferences.getInstance();
  final service = TorProxyService(preferences: preferences);
  final previousOverrides = HttpOverrides.current;
  final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = Completer<int>();
  proxy.listen((socket) async {
    final reader = _SocksTestReader(socket);
    try {
      await reader.read(3);
      socket.add(const [5, 0]);
      await socket.flush();
      final header = await reader.read(4);
      switch (header[3]) {
        case 1:
          await reader.read(4);
        case 3:
          final length = (await reader.read(1))[0];
          await reader.read(length);
        case 4:
          await reader.read(16);
        default:
          throw const FormatException('Unexpected SOCKS address type');
      }
      final bytes = await reader.read(2);
      port.complete((bytes[0] << 8) | bytes[1]);
      socket.add(const [5, 5, 0, 1, 0, 0, 0, 0, 0, 0]);
      await socket.flush();
    } catch (error, stack) {
      if (!port.isCompleted) port.completeError(error, stack);
    } finally {
      await reader.cancel();
      socket.destroy();
    }
  });
  try {
    service.install();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    final channel = service.connectWebSocket(Uri.parse(url));
    await expectLater(
        channel.ready.timeout(const Duration(seconds: 5)), throwsA(anything));
    unawaited(channel.sink.close().catchError((_) {}));
    return await port.future.timeout(const Duration(seconds: 5));
  } finally {
    await proxy.close();
    HttpOverrides.global = previousOverrides;
  }
}
