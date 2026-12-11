// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:shared_preferences/shared_preferences.dart';

const _discoveryCert = 'test/fixtures/zap_tls/test-cert.pem';
const _discoveryKey = 'test/fixtures/zap_tls/test-only-key.pem';
const _callbackCert = 'test/fixtures/zap_tls/test-callback-cert.pem';
const _callbackKey = 'test/fixtures/zap_tls/test-callback-only-key.pem';

SecurityContext _serverContext(String cert, String key) => SecurityContext()
  ..useCertificateChain(cert)
  ..usePrivateKey(key);

SecurityContext _trustedDiscoveryOnly() =>
    SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates(_discoveryCert);

class _DomainSocksProxy {
  _DomainSocksProxy(this.server, this.portByHost);

  final ServerSocket server;
  final Map<String, int> portByHost;
  final List<String> connectedHosts = [];
  final List<int> addressTypes = [];
  final List<Socket> _sockets = [];

  int get port => server.port;

  static Future<_DomainSocksProxy> start(Map<String, int> portByHost) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _DomainSocksProxy(server, portByHost);
    server.listen(proxy._handle);
    return proxy;
  }

  void _handle(Socket client) {
    _sockets.add(client);
    var stage = 0;
    var buffer = <int>[];
    Socket? upstream;
    client.listen(
      (data) async {
        if (stage == 2 && upstream != null) {
          upstream!.add(data);
          return;
        }
        buffer.addAll(data);
        if (stage == 0 && buffer.length >= 3) {
          buffer = buffer.sublist(3);
          client.add(const [5, 0]);
          stage = 1;
        }
        if (stage != 1 || buffer.length < 5) return;
        final command = buffer[1];
        final atyp = buffer[3];
        if (command != 1) {
          client.add(const [5, 7, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 3;
          await client.flush();
          await client.close();
          return;
        }
        String? host;
        late int targetPort;
        late List<int> remainder;
        if (atyp == 3) {
          final len = buffer[4];
          if (buffer.length < 7 + len) return;
          host = ascii.decode(buffer.sublist(5, 5 + len));
          targetPort = (buffer[5 + len] << 8) | buffer[6 + len];
          remainder = buffer.sublist(7 + len);
        } else if (atyp == 1) {
          if (buffer.length < 10) return;
          host = buffer.sublist(4, 8).join('.');
          targetPort = (buffer[8] << 8) | buffer[9];
          remainder = buffer.sublist(10);
        } else {
          client.add(const [5, 8, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 3;
          await client.flush();
          await client.close();
          return;
        }
        addressTypes.add(atyp);
        connectedHosts.add('$host:$targetPort');
        final upstreamPort = portByHost[host];
        if (upstreamPort == null) {
          client.add(const [5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 3;
          await client.flush();
          await client.close();
          return;
        }
        buffer = [];
        upstream = await Socket.connect(
          InternetAddress.loopbackIPv4,
          upstreamPort,
        );
        _sockets.add(upstream!);
        upstream!.listen(
          client.add,
          onDone: client.destroy,
          onError: (Object _) => client.destroy(),
        );
        client.add(const [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
        stage = 2;
        if (remainder.isNotEmpty) {
          upstream!.add(remainder);
        }
      },
      onDone: () => upstream?.destroy(),
      onError: (Object _) => upstream?.destroy(),
    );
  }

  Future<void> close() async {
    for (final socket in _sockets) {
      socket.destroy();
    }
    await server.close();
  }
}

class _TlsNwcRelay {
  _TlsNwcRelay(this.server);

  final HttpServer server;
  final List<NostrEvent> requests = [];
  final Completer<void> subscribed = Completer<void>();
  final Completer<void> published = Completer<void>();
  final Completer<void> _eoseRelease = Completer<void>();
  int sockets = 0;

  int get port => server.port;

  void releaseEose() {
    if (!_eoseRelease.isCompleted) _eoseRelease.complete();
  }

  static Future<_TlsNwcRelay> start({
    required SecurityContext context,
    required String walletSecret,
    bool holdEose = false,
    bool replyToRequest = true,
  }) async {
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    final relay = _TlsNwcRelay(server);
    if (!holdEose) relay._eoseRelease.complete();
    server.listen((httpReq) async {
      relay.sockets++;
      final ws = await WebSocketTransformer.upgrade(httpReq);
      String? subId;
      ws.listen((raw) async {
        final frame = jsonDecode(raw as String) as List<dynamic>;
        if (frame[0] == 'REQ') {
          subId = frame[1] as String;
          if (!relay.subscribed.isCompleted) relay.subscribed.complete();
          await relay._eoseRelease.future;
          try {
            ws.add(jsonEncode(['EOSE', subId]));
          } catch (_) {}
        } else if (frame[0] == 'EVENT') {
          final event =
              NostrEvent.fromJsonVerified(frame[1] as Map<String, dynamic>)!;
          relay.requests.add(event);
          if (!relay.published.isCompleted) relay.published.complete();
          if (replyToRequest && subId != null) {
            final encrypted = await nip44.Nip44.encryptMessage(
              jsonEncode({
                'result_type': 'pay_invoice',
                'result': {'preimage': '55' * 32},
              }),
              walletSecret,
              event.pubkey,
            );
            final reply = NostrEvent.sign(
              privateKeyHex: walletSecret,
              kind: kNwcResponseKind,
              content: encrypted,
              tags: [
                ['p', event.pubkey],
                ['e', event.id],
              ],
            );
            ws.add(jsonEncode(['EVENT', subId, reply.toJson()]));
          }
        }
      });
    });
    return relay;
  }

  Future<void> close() => server.close(force: true);
}

void main() {
  final walletSecret = 'aa' * 32;
  final walletPubkey = bip340.getPublicKey(walletSecret);
  final clientSecret = 'bb' * 32;
  HttpOverrides? previousOverrides;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    previousOverrides = HttpOverrides.current;
  });

  tearDown(() {
    HttpOverrides.global = previousOverrides;
  });

  NwcConnection loopbackConnection(int port) => NwcConnection(
        walletPubkey: walletPubkey,
        relays: ['ws://127.0.0.1:$port'],
        secret: clientSecret,
      );

  test(
    'pay_invoice rejects missing guards, unapproved methods and malformed params before claiming control or opening sockets',
    () async {
      final trap = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var connections = 0;
      trap.listen((socket) {
        connections++;
        socket.destroy();
      });
      addTearDown(trap.close);

      final conn = loopbackConnection(trap.port);
      final route = NwcRelayRoute.loopbackForTesting();
      var beforePublishCalls = 0;
      var gateCalls = 0;

      // Omitting any of the four required pay_invoice guards throws ArgumentError
      // synchronously without claiming publicationControl or running callbacks.
      final reusableControl = NwcPublicationControl();
      await expectLater(
        () => sendNwcRequest(
          connection: conn,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          beforePublish: (_) async {
            beforePublishCalls++;
            return true;
          },
          beforePublicationAttempt: () {
            gateCalls++;
            return true;
          },
          relayRoute: route,
        ),
        throwsArgumentError,
      );
      await expectLater(
        () => sendNwcRequest(
          connection: conn,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: reusableControl,
          beforePublicationAttempt: () {
            gateCalls++;
            return true;
          },
          relayRoute: route,
        ),
        throwsArgumentError,
      );
      await expectLater(
        () => sendNwcRequest(
          connection: conn,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: reusableControl,
          beforePublish: (_) async {
            beforePublishCalls++;
            return true;
          },
          relayRoute: route,
        ),
        throwsArgumentError,
      );
      await expectLater(
        () => sendNwcRequest(
          connection: conn,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: reusableControl,
          beforePublish: (_) async {
            beforePublishCalls++;
            return true;
          },
          beforePublicationAttempt: () {
            gateCalls++;
            return true;
          },
        ),
        throwsArgumentError,
      );

      // Spend-capable or variant methods cannot fall into unguarded broadcast.
      for (final badMethod in [
        '',
        'PAY_INVOICE',
        ' pay_invoice',
        'pay_invoice ',
        'pay_keysend',
        'multi_pay_invoice',
        'multi_pay_keysend',
        'make_invoice',
      ]) {
        await expectLater(
          () => sendNwcRequest(
            connection: conn,
            relayService: RelayService(),
            method: badMethod,
            params: const {'invoice': 'lnbc1test'},
            publicationControl: reusableControl,
            beforePublish: (_) async {
              beforePublishCalls++;
              return true;
            },
            beforePublicationAttempt: () {
              gateCalls++;
              return true;
            },
            relayRoute: route,
          ),
          throwsArgumentError,
        );
      }

      // Malformed invoice params and invalid connection fields also fail before
      // claiming publicationControl.
      for (final badParams in <Map<String, dynamic>>[
        const {},
        const {'invoice': ''},
        const {'invoice': '   '},
        const {'invoice': ' lnbc1test'},
        const {'invoice': 'lnbc1test '},
        const {'invoice': 123},
        const {'invoice': 'lnbc1test', 'amount': 1000},
      ]) {
        await expectLater(
          () => sendNwcRequest(
            connection: conn,
            relayService: RelayService(),
            method: 'pay_invoice',
            params: badParams,
            publicationControl: reusableControl,
            beforePublish: (_) async {
              beforePublishCalls++;
              return true;
            },
            beforePublicationAttempt: () {
              gateCalls++;
              return true;
            },
            relayRoute: route,
          ),
          throwsArgumentError,
        );
      }

      for (final badConn in [
        NwcConnection(
          walletPubkey: 'not-hex',
          relays: ['ws://127.0.0.1:${trap.port}'],
          secret: clientSecret,
        ),
        NwcConnection(
          walletPubkey: walletPubkey,
          relays: ['ws://127.0.0.1:${trap.port}'],
          secret: 'AA' * 32,
        ),
        NwcConnection(
          walletPubkey: walletPubkey,
          relays: const [],
          secret: clientSecret,
        ),
        NwcConnection(
          walletPubkey: walletPubkey,
          relays: List.generate(9, (i) => 'ws://127.0.0.1:${1000 + i}'),
          secret: clientSecret,
        ),
      ]) {
        await expectLater(
          () => sendNwcRequest(
            connection: badConn,
            relayService: RelayService(),
            method: 'pay_invoice',
            params: const {'invoice': 'lnbc1test'},
            publicationControl: reusableControl,
            beforePublish: (_) async {
              beforePublishCalls++;
              return true;
            },
            beforePublicationAttempt: () {
              gateCalls++;
              return true;
            },
            relayRoute: route,
          ),
          throwsArgumentError,
        );
      }

      expect(beforePublishCalls, 0);
      expect(gateCalls, 0);
      expect(connections, 0);
      // reusableControl was never claimed by any rejected call above.
      reusableControl.cancel();
      await expectLater(
        sendNwcRequest(
          connection: conn,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: reusableControl,
          beforePublish: (_) async => true,
          beforePublicationAttempt: () => true,
          relayRoute: route,
        ),
        throwsA(isA<NwcRequestCancelledBeforePublication>()),
      );
    },
  );

  test(
    'production NwcRelayRoute rejects uninstalled or superseded TorProxyService and unapproved relay URLs before beforePublish',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final uninstalled = TorProxyService(preferences: prefs);
      var beforePublishCalls = 0;

      // 1) Uninstalled TorProxyService fails closed before beforePublish.
      await expectLater(
        sendNwcRequest(
          connection: NwcConnection(
            walletPubkey: walletPubkey,
            relays: const ['wss://zaptest.example.org'],
            secret: clientSecret,
          ),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: NwcPublicationControl(),
          beforePublish: (_) async {
            beforePublishCalls++;
            return true;
          },
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute(uninstalled),
        ),
        throwsA(isA<NwcRoutingRejected>()),
      );

      // 2) Superseded TorProxyService fails closed before beforePublish.
      final firstTor = TorProxyService(preferences: prefs)..install();
      final secondTor = TorProxyService(preferences: prefs)..install();
      await expectLater(
        sendNwcRequest(
          connection: NwcConnection(
            walletPubkey: walletPubkey,
            relays: const ['wss://zaptest.example.org'],
            secret: clientSecret,
          ),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: NwcPublicationControl(),
          beforePublish: (_) async {
            beforePublishCalls++;
            return true;
          },
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute(firstTor),
        ),
        throwsA(isA<NwcRoutingRejected>()),
      );

      // 3) Unapproved production relay URLs fail closed before beforePublish.
      for (final badRelay in [
        'ws://zaptest.example.org',
        'ws://127.0.0.1:8080',
        'wss://127.0.0.1:8443',
        'wss://8.8.8.8',
        'wss://localhost:8443',
        'wss://relay.local',
        'wss://relay.internal',
        'wss://user:pass@zaptest.example.org',
        'wss://zaptest.example.org#frag',
        'wss://walletrelay234567.onion', // Tor disabled on secondTor!
      ]) {
        await expectLater(
          sendNwcRequest(
            connection: NwcConnection(
              walletPubkey: walletPubkey,
              relays: [badRelay],
              secret: clientSecret,
            ),
            relayService: RelayService(),
            method: 'pay_invoice',
            params: const {'invoice': 'lnbc1test'},
            publicationControl: NwcPublicationControl(),
            beforePublish: (_) async {
              beforePublishCalls++;
              return true;
            },
            beforePublicationAttempt: () => true,
            relayRoute: NwcRelayRoute(secondTor),
          ),
          throwsA(isA<NwcRoutingRejected>()),
          reason: 'Expected $badRelay to be rejected',
        );
      }

      // 4) Loopback test route rejects non-loopback or malformed URLs.
      for (final badLoopback in [
        'ws://zaptest.example.org:8080',
        'ws://localhost:8080',
        'wss://127.0.0.1:8443',
        'ws://127.0.0.1',
      ]) {
        await expectLater(
          sendNwcRequest(
            connection: NwcConnection(
              walletPubkey: walletPubkey,
              relays: [badLoopback],
              secret: clientSecret,
            ),
            relayService: RelayService(),
            method: 'pay_invoice',
            params: const {'invoice': 'lnbc1test'},
            publicationControl: NwcPublicationControl(),
            beforePublish: (_) async {
              beforePublishCalls++;
              return true;
            },
            beforePublicationAttempt: () => true,
            relayRoute: NwcRelayRoute.loopbackForTesting(),
          ),
          throwsA(isA<NwcRoutingRejected>()),
          reason: 'Expected $badLoopback to be rejected by loopback route',
        );
      }

      expect(beforePublishCalls, 0);
    },
  );

  test(
    'production NwcRelayRoute tunnels wss:// and .onion NWC pay_invoice over SOCKS5 TLS and fails closed on cert mismatch or proxy failure',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();

      final goodRelay = await _TlsNwcRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: walletSecret,
      );
      final wrongCertRelay = await _TlsNwcRelay.start(
        context: _serverContext(_callbackCert, _callbackKey),
        walletSecret: walletSecret,
      );
      final socks = await _DomainSocksProxy.start({
        'zaptest.example.org': goodRelay.port,
      });
      addTearDown(goodRelay.close);
      addTearDown(wrongCertRelay.close);
      addTearDown(socks.close);

      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: socks.port,
      );

      final control = NwcPublicationControl();
      String? preparedId;
      var gateCalls = 0;
      final response = await sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: walletPubkey,
          relays: const ['wss://zaptest.example.org/nwc'],
          secret: clientSecret,
        ),
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'lnbc1test'},
        publicationControl: control,
        beforePublish: (id) async {
          preparedId = id;
          return true;
        },
        beforePublicationAttempt: () {
          gateCalls++;
          return true;
        },
        relayRoute: NwcRelayRoute(
          torService,
          securityContextForTesting: _trustedDiscoveryOnly(),
        ),
        overallTimeout: const Duration(seconds: 5),
      );

      expect(response?.success, isTrue);
      expect(response?.requestId, preparedId);
      expect(control.publicationAttempted, isTrue);
      expect(gateCalls, 1);
      expect(goodRelay.requests, hasLength(1));
      // Domain name sent directly to SOCKS5 (ATYP=3), never resolved locally.
      expect(socks.addressTypes, [3]);
      expect(socks.connectedHosts, ['zaptest.example.org:443']);

      // Wrong TLS SAN over SOCKS5 fails closed without publishing.
      final badSocks = await _DomainSocksProxy.start({
        'zaptest.example.org': wrongCertRelay.port,
        'walletrelay234567.onion': wrongCertRelay.port,
      });
      addTearDown(badSocks.close);
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: badSocks.port,
      );

      final badCertControl = NwcPublicationControl();
      await expectLater(
        sendNwcRequest(
          connection: NwcConnection(
            walletPubkey: walletPubkey,
            relays: const ['wss://zaptest.example.org/nwc'],
            secret: clientSecret,
          ),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: badCertControl,
          beforePublish: (_) async => true,
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute(
            torService,
            securityContextForTesting: _trustedDiscoveryOnly(),
          ),
        ),
        throwsA(
          isA<NwcRequestUnavailable>().having(
            (e) => e.problem,
            'problem',
            NwcRequestProblem.connection,
          ),
        ),
      );
      expect(badCertControl.publicationAttempted, isFalse);
      expect(wrongCertRelay.requests, isEmpty);

      // .onion is permitted when Tor is enabled and goes exclusively to SOCKS5.
      final onionControl = NwcPublicationControl();
      await expectLater(
        sendNwcRequest(
          connection: NwcConnection(
            walletPubkey: walletPubkey,
            relays: const ['wss://walletrelay234567.onion/nwc'],
            secret: clientSecret,
          ),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: onionControl,
          beforePublish: (_) async => true,
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute(
            torService,
            securityContextForTesting: _trustedDiscoveryOnly(),
          ),
        ),
        throwsA(isA<NwcRequestUnavailable>()),
      );
      expect(onionControl.publicationAttempted, isFalse);
      expect(badSocks.connectedHosts.last, 'walletrelay234567.onion:443');

      // Closed SOCKS5 proxy fails closed without direct fallback.
      final deadProxy =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = deadProxy.port;
      await deadProxy.close();
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: deadPort,
      );
      final priorGoodSockets = goodRelay.sockets;
      final deadControl = NwcPublicationControl();
      await expectLater(
        sendNwcRequest(
          connection: NwcConnection(
            walletPubkey: walletPubkey,
            relays: ['wss://zaptest.example.org:${goodRelay.port}/nwc'],
            secret: clientSecret,
          ),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: deadControl,
          beforePublish: (_) async => true,
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute(
            torService,
            securityContextForTesting: _trustedDiscoveryOnly(),
          ),
        ),
        throwsA(isA<NwcRequestUnavailable>()),
      );
      expect(deadControl.publicationAttempted, isFalse);
      expect(goodRelay.sockets, priorGoodSockets);
    },
  );

  test(
    'cancel or Tor route change during stalled WebSocket upgrade tears down underlying TCP socket immediately without relay fallback',
    () async {
      // Raw TCP server accepts HTTP upgrade bytes and deliberately never replies,
      // letting us observe exact peer TCP teardown when client.close(force: true) runs.
      Future<(ServerSocket, Completer<void>, Completer<void>)>
          startStalledUpgradeServer() async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final accepted = Completer<void>();
        final closed = Completer<void>();
        server.listen((socket) {
          socket.listen(
            (_) {
              if (!accepted.isCompleted) accepted.complete();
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
        return (server, accepted, closed);
      }

      // Case A: explicit publicationControl.cancel() aborts stalled upgrade TCP socket.
      final (stalledA, acceptedA, closedA) = await startStalledUpgradeServer();
      final fallbackTrapA =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var fallbackHitsA = 0;
      fallbackTrapA.listen((s) {
        fallbackHitsA++;
        s.destroy();
      });
      addTearDown(stalledA.close);
      addTearDown(fallbackTrapA.close);

      final controlA = NwcPublicationControl();
      final pendingA = sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: walletPubkey,
          relays: [
            'ws://127.0.0.1:${stalledA.port}',
            'ws://127.0.0.1:${fallbackTrapA.port}',
          ],
          secret: clientSecret,
        ),
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'lnbc1test'},
        publicationControl: controlA,
        beforePublish: (_) async => true,
        beforePublicationAttempt: () => true,
        relayRoute: NwcRelayRoute.loopbackForTesting(),
      );
      final expectedA = expectLater(
        pendingA,
        throwsA(isA<NwcRequestCancelledBeforePublication>()),
      );
      await acceptedA.future.timeout(const Duration(seconds: 3));
      controlA.cancel();
      await expectedA.timeout(const Duration(seconds: 2));
      await closedA.future.timeout(const Duration(seconds: 2));
      expect(controlA.publicationAttempted, isFalse);
      expect(fallbackHitsA, 0);

      // Case B: Tor route change (without caller calling control.cancel())
      // aborts stalled upgrade TCP socket and throws NwcRoutingRejected.
      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();
      final (stalledB, acceptedB, closedB) = await startStalledUpgradeServer();
      final fallbackTrapB =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var fallbackHitsB = 0;
      fallbackTrapB.listen((s) {
        fallbackHitsB++;
        s.destroy();
      });
      addTearDown(stalledB.close);
      addTearDown(fallbackTrapB.close);

      final controlB = NwcPublicationControl();
      final pendingB = sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: walletPubkey,
          relays: [
            'ws://127.0.0.1:${stalledB.port}',
            'ws://127.0.0.1:${fallbackTrapB.port}',
          ],
          secret: clientSecret,
        ),
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'lnbc1test'},
        publicationControl: controlB,
        beforePublish: (_) async => true,
        beforePublicationAttempt: () => true,
        relayRoute: NwcRelayRoute.loopbackForTesting(routing: torService),
      );
      final expectedB = expectLater(
        pendingB,
        throwsA(isA<NwcRoutingRejected>()),
      );
      await acceptedB.future.timeout(const Duration(seconds: 3));
      await torService.save(enabled: true, host: '127.0.0.1', port: 9050);
      await expectedB.timeout(const Duration(seconds: 2));
      await closedB.future.timeout(const Duration(seconds: 2));
      expect(controlB.publicationAttempted, isFalse);
      expect(fallbackHitsB, 0);
    },
  );

  test(
    'route invalidation during beforePublish, held EOSE, synchronous final gate, and post-publish wait obeys exact pre/post-publish semantics',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();

      final relay1 = await _TlsNwcRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: walletSecret,
        holdEose: true,
      );
      final relay2 = await _TlsNwcRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: walletSecret,
      );
      final socks = await _DomainSocksProxy.start({
        'zaptest.example.org': relay1.port,
        'fallback.example.org': relay2.port,
      });
      addTearDown(relay1.close);
      addTearDown(relay2.close);
      addTearDown(socks.close);

      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: socks.port,
      );

      // 1) Route change during beforePublish stops before opening any socket.
      final prepEntered = Completer<void>();
      final prepControl = NwcPublicationControl();
      final prepFuture = sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: walletPubkey,
          relays: const [
            'wss://zaptest.example.org/nwc',
            'wss://fallback.example.org/nwc',
          ],
          secret: clientSecret,
        ),
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'lnbc1test'},
        publicationControl: prepControl,
        beforePublish: (_) async {
          prepEntered.complete();
          await Completer<void>().future;
          return true;
        },
        beforePublicationAttempt: () => true,
        relayRoute: NwcRelayRoute(
          torService,
          securityContextForTesting: _trustedDiscoveryOnly(),
        ),
      );
      final prepOutcome = expectLater(
        prepFuture,
        throwsA(isA<NwcRoutingRejected>()),
      );
      await prepEntered.future.timeout(const Duration(seconds: 3));
      await torService.disable();
      await prepOutcome.timeout(const Duration(seconds: 2));
      expect(prepControl.publicationAttempted, isFalse);
      expect(relay1.sockets, 0);
      expect(relay2.sockets, 0);

      // Re-enable SOCKS proxy for next checks.
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: socks.port,
      );

      // 2) Route change during held EOSE stops without publishing or fallback.
      final eoseControl = NwcPublicationControl();
      final eoseFuture = sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: walletPubkey,
          relays: const [
            'wss://zaptest.example.org/nwc',
            'wss://fallback.example.org/nwc',
          ],
          secret: clientSecret,
        ),
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'lnbc1test'},
        publicationControl: eoseControl,
        beforePublish: (_) async => true,
        beforePublicationAttempt: () => true,
        relayRoute: NwcRelayRoute(
          torService,
          securityContextForTesting: _trustedDiscoveryOnly(),
        ),
      );
      final eoseOutcome = expectLater(
        eoseFuture,
        throwsA(isA<NwcRoutingRejected>()),
      );
      await relay1.subscribed.future.timeout(const Duration(seconds: 3));
      await torService.disable();
      await eoseOutcome.timeout(const Duration(seconds: 2));
      expect(eoseControl.publicationAttempted, isFalse);
      expect(relay1.requests, isEmpty);
      expect(relay2.sockets, 0);

      // 3) Uninstalling HttpOverrides inside synchronous beforePublicationAttempt
      // blocks _beginPublication() synchronously before sink.add!
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: socks.port,
      );
      relay1.releaseEose();
      final gateControl = NwcPublicationControl();
      await expectLater(
        sendNwcRequest(
          connection: NwcConnection(
            walletPubkey: walletPubkey,
            relays: const [
              'wss://zaptest.example.org/nwc',
              'wss://fallback.example.org/nwc',
            ],
            secret: clientSecret,
          ),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: const {'invoice': 'lnbc1test'},
          publicationControl: gateControl,
          beforePublish: (_) async => true,
          beforePublicationAttempt: () {
            HttpOverrides.global = null;
            return true;
          },
          relayRoute: NwcRelayRoute(
            torService,
            securityContextForTesting: _trustedDiscoveryOnly(),
          ),
        ),
        throwsA(isA<NwcRoutingRejected>()),
      );
      expect(gateControl.publicationAttempted, isFalse);
      expect(relay1.requests, isEmpty);
      expect(relay2.sockets, 0);

      // 4) Route change AFTER publicationAttempted returns null (unknown outcome)
      // rather than throwing a pre-publication exception or trying relay 2.
      torService.install();
      final silentRelay = await _TlsNwcRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: walletSecret,
        replyToRequest: false,
      );
      final postSocks = await _DomainSocksProxy.start({
        'zaptest.example.org': silentRelay.port,
        'fallback.example.org': relay2.port,
      });
      addTearDown(silentRelay.close);
      addTearDown(postSocks.close);
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: postSocks.port,
      );

      final postControl = NwcPublicationControl();
      final postFuture = sendNwcRequest(
        connection: NwcConnection(
          walletPubkey: walletPubkey,
          relays: const [
            'wss://zaptest.example.org/nwc',
            'wss://fallback.example.org/nwc',
          ],
          secret: clientSecret,
        ),
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'lnbc1test'},
        publicationControl: postControl,
        beforePublish: (_) async => true,
        beforePublicationAttempt: () => true,
        relayRoute: NwcRelayRoute(
          torService,
          securityContextForTesting: _trustedDiscoveryOnly(),
        ),
        overallTimeout: const Duration(seconds: 30),
      );
      await silentRelay.published.future.timeout(const Duration(seconds: 3));
      expect(postControl.publicationAttempted, isTrue);
      await torService.disable();
      expect(await postFuture.timeout(const Duration(seconds: 2)), isNull);
      expect(silentRelay.requests, hasLength(1));
      expect(relay2.sockets, 0);
    },
  );
}
