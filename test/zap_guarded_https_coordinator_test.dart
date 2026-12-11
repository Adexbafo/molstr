// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/zap_guarded_fixture_coordinator.dart';
import 'support/zap_loopback_nwc_bridge.dart';

const _dir = 'test/fixtures/zap_validation';
const _discoveryCert = 'test/fixtures/zap_tls/test-cert.pem';
const _discoveryKey = 'test/fixtures/zap_tls/test-only-key.pem';
const _callbackCert = 'test/fixtures/zap_tls/test-callback-cert.pem';
const _callbackKey = 'test/fixtures/zap_tls/test-callback-only-key.pem';
const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';

SecurityContext _serverContext(String cert, String key) => SecurityContext()
  ..useCertificateChain(cert)
  ..usePrivateKey(key);

SecurityContext _trustedContext() => SecurityContext(withTrustedRoots: false)
  ..setTrustedCertificates(_discoveryCert)
  ..setTrustedCertificates(_callbackCert);

Future<HttpServer> _tlsServer(
  SecurityContext context,
  FutureOr<void> Function(HttpRequest) handler,
) async {
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    context,
  );
  server.listen((request) async {
    await handler(request);
  });
  return server;
}

class _MultiHostFakeTor {
  _MultiHostFakeTor(
    this.server,
    this.dnsMap,
    this.portByIp,
    this.portByHost,
    this.rejectHosts,
  );

  final ServerSocket server;
  final Map<String, List<int>> dnsMap;
  final Map<String, int> portByIp;
  final Map<String, int> portByHost;
  final Set<String> rejectHosts;
  final List<String> resolvedHosts = [];
  final List<String> connectedAddresses = [];
  final List<Socket> _sockets = [];

  int get port => server.port;

  static Future<_MultiHostFakeTor> start({
    required Map<String, List<int>> dnsMap,
    required Map<String, int> portByIp,
    Map<String, int> portByHost = const {},
    Set<String> rejectHosts = const {},
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _MultiHostFakeTor(
      server,
      dnsMap,
      portByIp,
      portByHost,
      rejectHosts,
    );
    server.listen(proxy._handle);
    return proxy;
  }

  void _handle(Socket socket) {
    _sockets.add(socket);
    var stage = 0;
    var buffer = <int>[];
    Socket? upstream;
    socket.listen(
      (data) async {
        if (stage == 2 && upstream != null) {
          upstream!.add(data);
          return;
        }
        buffer.addAll(data);
        if (stage == 0 && buffer.length >= 3) {
          buffer = buffer.sublist(3);
          socket.add([5, 0]);
          stage = 1;
        }
        if (stage != 1 || buffer.length < 5) return;
        final command = buffer[1], type = buffer[3];
        if (command == 0xf0 && type == 3) {
          final length = buffer[4];
          if (buffer.length < 7 + length) return;
          final host = ascii.decode(buffer.sublist(5, 5 + length));
          resolvedHosts.add(host);
          final answer = dnsMap[host];
          if (rejectHosts.contains(host) || answer == null) {
            socket.add([5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
          } else {
            socket.add([5, 0, 0, 1, ...answer, 0, 0]);
          }
          stage = 3;
          await socket.flush();
          await socket.close();
        } else if (command == 1 && type == 3) {
          final length = buffer[4];
          if (buffer.length < 7 + length) return;
          final host = ascii.decode(buffer.sublist(5, 5 + length));
          final targetPort = (buffer[5 + length] << 8) | buffer[6 + length];
          connectedAddresses.add('$host:$targetPort');
          final upstreamPort = portByHost[host];
          if (rejectHosts.contains(host) || upstreamPort == null) {
            socket.add([5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
            stage = 3;
            await socket.flush();
            await socket.close();
            return;
          }
          final remainder = buffer.sublist(7 + length);
          buffer = [];
          upstream = await Socket.connect(
            InternetAddress.loopbackIPv4,
            upstreamPort,
          );
          _sockets.add(upstream!);
          upstream!.listen(
            socket.add,
            onDone: socket.destroy,
            onError: (_) => socket.destroy(),
          );
          socket.add([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 2;
          if (remainder.isNotEmpty) {
            upstream!.add(remainder);
          }
        } else if (command == 1 && type == 1 && buffer.length >= 10) {
          final ip = buffer.sublist(4, 8).join('.');
          final targetPort = buffer[8] * 256 + buffer[9];
          connectedAddresses.add('$ip:$targetPort');
          final upstreamPort = portByIp[ip];
          if (upstreamPort == null) {
            socket.add([5, 5, 0, 1, 0, 0, 0, 0, 0, 0]);
            stage = 3;
            await socket.flush();
            await socket.close();
            return;
          }
          final remainder = buffer.sublist(10);
          buffer = [];
          upstream = await Socket.connect(
            InternetAddress.loopbackIPv4,
            upstreamPort,
          );
          _sockets.add(upstream!);
          upstream!.listen(
            socket.add,
            onDone: socket.destroy,
            onError: (_) => socket.destroy(),
          );
          socket.add([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 2;
          if (remainder.isNotEmpty) {
            upstream!.add(remainder);
          }
        }
      },
      onDone: () => upstream?.destroy(),
      onError: (_) => upstream?.destroy(),
    );
  }

  Future<void> close() async {
    for (final socket in _sockets) {
      socket.destroy();
    }
    await server.close();
  }
}

Future<void> _waitReleased(GuardedFixtureOwner owner) async {
  for (var i = 0; i < 100 && owner.active != 0; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(owner.active, 0);
}

void main() {
  final note = NostrEvent.fromJsonVerified(
    jsonDecode(File('$_dir/target.json').readAsStringSync())
        as Map<String, dynamic>,
  )!;
  final request = NostrEvent.fromJsonVerified(
    jsonDecode(File('$_dir/request.json').readAsStringSync())
        as Map<String, dynamic>,
  )!;
  final invoice = File('$_dir/invoice.txt').readAsStringSync().trim();
  final baseNow = DateTime.fromMillisecondsSinceEpoch(
    1700000100 * 1000,
    isUtc: true,
  );
  final profile = NostrEvent.sign(
    privateKeyHex: '11' * 32,
    kind: 0,
    createdAt: 1700000001,
    content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
  );

  const continuityId =
      'f1f2f3f4f5f6f7f8f9fafbfcfdfeff00112233445566778899aabbccddeeff01';
  late Directory temp;
  late ZapNwcAttemptJournal journal;
  late GuardedFixtureContext context;
  late GuardedFixtureOwner owner;
  late TorProxyService torService;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('zap-guarded-https-');
    journal = ZapNwcAttemptJournal(
      '${temp.path}/journal.sqlite',
      continuityId: continuityId,
    );
    expect(await journal.initializeNew(), ZapNwcJournalResult.created);
    context = GuardedFixtureContext(
      sender: request.pubkey,
      profileId: profile.id,
      wallTime: baseNow,
    );
    owner = GuardedFixtureOwner();
    SharedPreferences.setMockInitialValues({});
    torService = TorProxyService(
      preferences: await SharedPreferences.getInstance(),
    );
  });

  tearDown(() => temp.deleteSync(recursive: true));

  String discoveryJson({required String callback}) => jsonEncode({
        'callback': callback,
        'minSendable': 1000,
        'maxSendable': 1000000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': 'ab' * 32,
      });

  test(
    'pinned direct HTTPS cross-host discovery/callback, cache reuse, journal and loopback NWC succeed',
    () async {
      var discoveryHits = 0;
      var callbackHits = 0;
      final discoveryServer = await _tlsServer(
        _serverContext(_discoveryCert, _discoveryKey),
        (incoming) async {
          discoveryHits++;
          expect(incoming.uri.path, '/.well-known/lnurlp/alice');
          incoming.response.write(
            discoveryJson(
              callback:
                  'https://callback.example.net/lnurlp/alice/pay?tenant=alpha',
            ),
          );
          await incoming.response.close();
        },
      );
      final callbackServer = await _tlsServer(
        _serverContext(_callbackCert, _callbackKey),
        (incoming) async {
          callbackHits++;
          expect(incoming.uri.path, '/lnurlp/alice/pay');
          expect(incoming.uri.queryParameters['tenant'], 'alpha');
          expect(incoming.uri.queryParameters['amount'], '21000');
          expect(
            incoming.uri.queryParameters['nostr'],
            jsonEncode(request.toJson()),
          );
          incoming.response.write(
            jsonEncode({'status': 'OK', 'pr': invoice}),
          );
          await incoming.response.close();
        },
      );
      addTearDown(() => discoveryServer.close(force: true));
      addTearDown(() => callbackServer.close(force: true));

      final resolvedHosts = <String>[];
      final connectedIps = <String>[];
      final lookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (host) async {
          resolvedHosts.add(host);
          if (host == 'zaptest.example.org') {
            return [InternetAddress('8.8.8.8')];
          }
          if (host == 'callback.example.net') {
            return [InternetAddress('9.9.9.9')];
          }
          return [];
        },
        connect: (address, port) {
          connectedIps.add('${address.address}:$port');
          final targetPort = address.address == '8.8.8.8'
              ? discoveryServer.port
              : callbackServer.port;
          return Socket.startConnect(InternetAddress.loopbackIPv4, targetPort);
        },
        securityContext: _trustedContext(),
        environmentProxy: (_) => 'DIRECT',
      );
      final resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        clock: () => context.wallTime,
      );

      String? persistedId;
      String? sentInvoice;
      final wallet = await LocalFakeNwcRelay.start((socket, sub, event) async {
        final found = await journal.lookup(
          network: ZapInvoiceNetwork.bitcoin,
          paymentHash: _hash,
        );
        persistedId = found.requestId;
        final decrypted = await nip44.Nip44.decryptMessage(
          event.content,
          testWalletSecret,
          event.pubkey,
        );
        sentInvoice =
            (jsonDecode(decrypted) as Map)['params']['invoice'] as String;
        await sendFakeResponse(socket, sub, event);
      });
      addTearDown(wallet.close);

      GuardedFixtureInput buildAttempt() => GuardedFixtureInput(
            target: note,
            profile: profile,
            request: request,
            expectedSender: request.pubkey,
            amountMsats: 21000,
            network: ZapInvoiceNetwork.bitcoin,
            context: context,
            resolver: resolver,
            callbackLookup: lookup,
            routingGeneration: () => torService.routingGeneration,
            journal: journal,
            relay: wallet,
          );

      final first = buildAttempt();
      expect(
        await owner.start(owner.issue(), first),
        GuardedFixtureResult.matchingObservation,
      );
      expect(first.reservationResult, ZapNwcJournalResult.reserved);
      expect(first.finalGateCalls, 1);
      expect(persistedId, first.signedRequestId);
      expect(sentInvoice, invoice);
      expect(discoveryHits, 1);
      expect(callbackHits, 1);
      expect(resolvedHosts, ['zaptest.example.org', 'callback.example.net']);
      expect(connectedIps, ['8.8.8.8:443', '9.9.9.9:443']);
      await _waitReleased(owner);

      // Second independent action reuses cached discovery (no second discovery
      // lookup) and is blocked at journal reservation before opening NWC socket.
      final second = buildAttempt();
      final priorSockets = wallet.sockets.length;
      expect(
        await owner.start(owner.issue(), second),
        GuardedFixtureResult.unknown,
      );
      expect(second.reservationResult, ZapNwcJournalResult.duplicate);
      expect(discoveryHits, 1);
      expect(callbackHits, 2);
      expect(wallet.sockets.length, priorSockets);
      expect(wallet.requests, hasLength(1));
      await _waitReleased(owner);
    },
  );

  test(
    'Tor SOCKS5 cross-host discovery and callback complete without local DNS leak',
    () async {
      final discoveryServer = await _tlsServer(
        _serverContext(_discoveryCert, _discoveryKey),
        (incoming) async {
          incoming.response.write(
            discoveryJson(callback: 'https://callback.example.net/pay'),
          );
          await incoming.response.close();
        },
      );
      final callbackServer = await _tlsServer(
        _serverContext(_callbackCert, _callbackKey),
        (incoming) async {
          expect(
            incoming.uri.queryParameters['nostr'],
            jsonEncode(request.toJson()),
          );
          incoming.response.write(jsonEncode({'pr': invoice}));
          await incoming.response.close();
        },
      );
      final fakeTor = await _MultiHostFakeTor.start(
        dnsMap: {
          'zaptest.example.org': [8, 8, 8, 8],
          'callback.example.net': [9, 9, 9, 9],
        },
        portByIp: {
          '8.8.8.8': discoveryServer.port,
          '9.9.9.9': callbackServer.port,
        },
      );
      addTearDown(() => discoveryServer.close(force: true));
      addTearDown(() => callbackServer.close(force: true));
      addTearDown(fakeTor.close);

      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );
      var localDns = 0;
      final lookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (_) async {
          localDns++;
          throw StateError('Target hostname must never resolve locally');
        },
        connect: (address, port) => Socket.startConnect(address, port),
        securityContext: _trustedContext(),
        environmentProxy: (_) => 'DIRECT',
      );
      final resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        clock: () => context.wallTime,
      );
      final wallet = await LocalFakeNwcRelay.start(
        (socket, sub, event) => sendFakeResponse(socket, sub, event),
      );
      addTearDown(wallet.close);

      final attempt = GuardedFixtureInput(
        target: note,
        profile: profile,
        request: request,
        expectedSender: request.pubkey,
        amountMsats: 21000,
        network: ZapInvoiceNetwork.bitcoin,
        context: context,
        resolver: resolver,
        callbackLookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        journal: journal,
        relay: wallet,
      );
      expect(
        await owner.start(owner.issue(), attempt),
        GuardedFixtureResult.matchingObservation,
      );
      expect(localDns, 0);
      expect(
        fakeTor.resolvedHosts,
        ['zaptest.example.org', 'callback.example.net'],
      );
      expect(fakeTor.connectedAddresses, ['8.8.8.8:443', '9.9.9.9:443']);
      expect(wallet.requests, hasLength(1));
      await _waitReleased(owner);
    },
  );

  test(
    'cross-host TLS certificate mismatch, private DNS, Tor failure and 302 redirect stop before reservation',
    () async {
      final discoveryServer = await _tlsServer(
        _serverContext(_discoveryCert, _discoveryKey),
        (incoming) async {
          incoming.response.write(
            discoveryJson(callback: 'https://callback.example.net/pay'),
          );
          await incoming.response.close();
        },
      );
      final redirectCallbackServer = await _tlsServer(
        _serverContext(_callbackCert, _callbackKey),
        (incoming) async {
          incoming.response.statusCode = 302;
          incoming.response.headers.set(
            'Location',
            'https://zaptest.example.org/leak',
          );
          await incoming.response.close();
        },
      );
      addTearDown(() => discoveryServer.close(force: true));
      addTearDown(() => redirectCallbackServer.close(force: true));

      final wallet = await LocalFakeNwcRelay.start(
        (socket, sub, event) => sendFakeResponse(socket, sub, event),
      );
      addTearDown(wallet.close);

      Future<void> expectStopped(
        ZapProviderHttpsLookup lookup,
      ) async {
        final resolver = ZapProviderResolver(
          lookup: lookup,
          routingGeneration: () => torService.routingGeneration,
          clock: () => context.wallTime,
        );
        final attempt = GuardedFixtureInput(
          target: note,
          profile: profile,
          request: request,
          expectedSender: request.pubkey,
          amountMsats: 21000,
          network: ZapInvoiceNetwork.bitcoin,
          context: context,
          resolver: resolver,
          callbackLookup: lookup,
          routingGeneration: () => torService.routingGeneration,
          journal: journal,
          relay: wallet,
        );
        expect(
          await owner.start(owner.issue(), attempt),
          GuardedFixtureResult.stopped,
        );
        expect(attempt.reservationStarted.isCompleted, isFalse);
        await _waitReleased(owner);
      }

      // 1) Wrong TLS SAN on callback host (serves discoveryServer's cert).
      await expectStopped(
        ZapProviderHttpsLookup.forTesting(
          routing: torService,
          resolveHost: (host) async => [
            InternetAddress(
                host == 'zaptest.example.org' ? '8.8.8.8' : '9.9.9.9'),
          ],
          connect: (_, __) => Socket.startConnect(
            InternetAddress.loopbackIPv4,
            discoveryServer.port,
          ),
          securityContext: _trustedContext(),
          environmentProxy: (_) => 'DIRECT',
        ),
      );

      // 2) Cross-host callback resolves to private IPv4 (SSRF blocked pre-connect).
      var callbackConnects = 0;
      await expectStopped(
        ZapProviderHttpsLookup.forTesting(
          routing: torService,
          resolveHost: (host) async => [
            InternetAddress(
              host == 'zaptest.example.org' ? '8.8.8.8' : '10.0.0.1',
            ),
          ],
          connect: (address, _) {
            if (address.address != '8.8.8.8') {
              callbackConnects++;
            }
            return Socket.startConnect(
              InternetAddress.loopbackIPv4,
              discoveryServer.port,
            );
          },
          securityContext: _trustedContext(),
          environmentProxy: (_) => 'DIRECT',
        ),
      );
      expect(callbackConnects, 0);

      // 3) Cross-host 302 redirect is refused without following.
      await expectStopped(
        ZapProviderHttpsLookup.forTesting(
          routing: torService,
          resolveHost: (host) async => [
            InternetAddress(
                host == 'zaptest.example.org' ? '8.8.8.8' : '9.9.9.9'),
          ],
          connect: (address, _) => Socket.startConnect(
            InternetAddress.loopbackIPv4,
            address.address == '8.8.8.8'
                ? discoveryServer.port
                : redirectCallbackServer.port,
          ),
          securityContext: _trustedContext(),
          environmentProxy: (_) => 'DIRECT',
        ),
      );

      // 4) Tor RESOLVE failure on callback never falls back to local DNS/direct.
      final fakeTor = await _MultiHostFakeTor.start(
        dnsMap: {
          'zaptest.example.org': [8, 8, 8, 8]
        },
        portByIp: {'8.8.8.8': discoveryServer.port},
        rejectHosts: {'callback.example.net'},
      );
      addTearDown(fakeTor.close);
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );
      var localDns = 0;
      await expectStopped(
        ZapProviderHttpsLookup.forTesting(
          routing: torService,
          resolveHost: (_) async {
            localDns++;
            throw StateError('DNS leak');
          },
          connect: (address, port) => Socket.startConnect(address, port),
          securityContext: _trustedContext(),
          environmentProxy: (_) => 'DIRECT',
        ),
      );
      expect(localDns, 0);
      expect(fakeTor.connectedAddresses, ['8.8.8.8:443']);
      expect(wallet.sockets, isEmpty);
      final lookupAfter = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(lookupAfter.status, ZapNwcJournalLookupStatus.notFound);
    },
  );

  test(
    'Tor routing change mid-callback aborts HTTPS socket before reservation',
    () async {
      final callbackEntered = Completer<void>();
      final releaseCallback = Completer<void>();
      final discoveryServer = await _tlsServer(
        _serverContext(_discoveryCert, _discoveryKey),
        (incoming) async {
          incoming.response.write(
            discoveryJson(callback: 'https://callback.example.net/pay'),
          );
          await incoming.response.close();
        },
      );
      final callbackServer = await _tlsServer(
        _serverContext(_callbackCert, _callbackKey),
        (incoming) async {
          if (!callbackEntered.isCompleted) {
            callbackEntered.complete();
          }
          await releaseCallback.future;
          try {
            incoming.response.write(jsonEncode({'pr': invoice}));
            await incoming.response.close();
          } catch (_) {}
        },
      );
      addTearDown(() {
        if (!releaseCallback.isCompleted) {
          releaseCallback.complete();
        }
        return Future.wait([
          discoveryServer.close(force: true),
          callbackServer.close(force: true),
        ]);
      });

      final lookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (host) async => [
          InternetAddress(
              host == 'zaptest.example.org' ? '8.8.8.8' : '9.9.9.9'),
        ],
        connect: (address, _) => Socket.startConnect(
          InternetAddress.loopbackIPv4,
          address.address == '8.8.8.8'
              ? discoveryServer.port
              : callbackServer.port,
        ),
        securityContext: _trustedContext(),
        environmentProxy: (_) => 'DIRECT',
      );
      final resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        clock: () => context.wallTime,
      );
      final wallet = await LocalFakeNwcRelay.start(
        (socket, sub, event) => sendFakeResponse(socket, sub, event),
      );
      addTearDown(wallet.close);

      final attempt = GuardedFixtureInput(
        target: note,
        profile: profile,
        request: request,
        expectedSender: request.pubkey,
        amountMsats: 21000,
        network: ZapInvoiceNetwork.bitcoin,
        context: context,
        resolver: resolver,
        callbackLookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        journal: journal,
        relay: wallet,
      );
      final run = owner.start(owner.issue(), attempt);
      await callbackEntered.future.timeout(const Duration(seconds: 3));
      await torService.save(enabled: true, host: '127.0.0.1', port: 9050);
      expect(await run, GuardedFixtureResult.stopped);
      expect(attempt.reservationStarted.isCompleted, isFalse);
      expect(wallet.sockets, isEmpty);
      await _waitReleased(owner);
    },
  );

  for (final invalidation in ['tor_route_change', 'resolver_ttl_expiry']) {
    test(
      '$invalidation during held NWC EOSE stops at final synchronous gate before publication',
      () async {
        final discoveryServer = await _tlsServer(
          _serverContext(_discoveryCert, _discoveryKey),
          (incoming) async {
            incoming.response.write(
              discoveryJson(callback: 'https://callback.example.net/pay'),
            );
            await incoming.response.close();
          },
        );
        final callbackServer = await _tlsServer(
          _serverContext(_callbackCert, _callbackKey),
          (incoming) async {
            incoming.response.write(jsonEncode({'pr': invoice}));
            await incoming.response.close();
          },
        );
        addTearDown(() => discoveryServer.close(force: true));
        addTearDown(() => callbackServer.close(force: true));

        var resolverTick = Duration.zero;
        final lookup = ZapProviderHttpsLookup.forTesting(
          routing: torService,
          resolveHost: (host) async => [
            InternetAddress(
                host == 'zaptest.example.org' ? '8.8.8.8' : '9.9.9.9'),
          ],
          connect: (address, _) => Socket.startConnect(
            InternetAddress.loopbackIPv4,
            address.address == '8.8.8.8'
                ? discoveryServer.port
                : callbackServer.port,
          ),
          securityContext: _trustedContext(),
          environmentProxy: (_) => 'DIRECT',
        );
        final resolver = ZapProviderResolver(
          lookup: lookup,
          routingGeneration: () => torService.routingGeneration,
          clock: () => context.wallTime,
          monotonicClock: () => resolverTick,
          successTtl: const Duration(seconds: 30),
        );
        final wallet = await LocalFakeNwcRelay.start(
          (socket, sub, event) => sendFakeResponse(socket, sub, event),
          holdEose: true,
        );
        addTearDown(wallet.close);

        final attempt = GuardedFixtureInput(
          target: note,
          profile: profile,
          request: request,
          expectedSender: request.pubkey,
          amountMsats: 21000,
          network: ZapInvoiceNetwork.bitcoin,
          context: context,
          resolver: resolver,
          callbackLookup: lookup,
          routingGeneration: () => torService.routingGeneration,
          journal: journal,
          relay: wallet,
        );
        final run = owner.start(owner.issue(), attempt);
        await wallet.subscribed.future.timeout(const Duration(seconds: 3));
        if (invalidation == 'tor_route_change') {
          await torService.save(enabled: true, host: '127.0.0.1', port: 9050);
        } else {
          // Invoice remains valid (1h expiry), but 30s discovery TTL expires.
          context.wallTime = context.wallTime.add(const Duration(seconds: 31));
          resolverTick += const Duration(seconds: 31);
        }
        wallet.releaseEose();
        expect(await run, GuardedFixtureResult.unknown);
        expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
        expect(attempt.finalGateCalls, 1);
        expect(wallet.requests, isEmpty);
        await _waitReleased(owner);
      },
    );
  }

  test(
    '3-hop Tor SOCKS5 + TLS discovery, cross-host callback, and wss:// NWC route succeed without local DNS or direct fallback',
    () async {
      final previousOverrides = HttpOverrides.current;
      addTearDown(() => HttpOverrides.global = previousOverrides);
      torService.install();

      final discoveryServer = await _tlsServer(
        _serverContext(_discoveryCert, _discoveryKey),
        (incoming) async {
          expect(incoming.uri.path, '/.well-known/lnurlp/alice');
          incoming.response.write(
            discoveryJson(
              callback: 'https://callback.example.net/lnurlp/alice/pay',
            ),
          );
          await incoming.response.close();
        },
      );
      final callbackServer = await _tlsServer(
        _serverContext(_callbackCert, _callbackKey),
        (incoming) async {
          expect(incoming.uri.path, '/lnurlp/alice/pay');
          incoming.response.write(jsonEncode({'status': 'OK', 'pr': invoice}));
          await incoming.response.close();
        },
      );
      final nwcEvents = <NostrEvent>[];
      final nwcRelayServer = await _tlsServer(
        _serverContext(_callbackCert, _callbackKey),
        (incoming) async {
          expect(incoming.uri.path, '/nwc');
          final ws = await WebSocketTransformer.upgrade(incoming);
          String? subId;
          ws.listen((raw) async {
            final frame = jsonDecode(raw as String) as List<dynamic>;
            if (frame[0] == 'REQ') {
              subId = frame[1] as String;
              ws.add(jsonEncode(['EOSE', subId]));
            } else if (frame[0] == 'EVENT') {
              final event = NostrEvent.fromJsonVerified(
                  frame[1] as Map<String, dynamic>)!;
              nwcEvents.add(event);
              if (subId != null) {
                await sendFakeResponse(ws, subId!, event);
              }
            }
          });
        },
      );
      addTearDown(() => discoveryServer.close(force: true));
      addTearDown(() => callbackServer.close(force: true));
      addTearDown(() => nwcRelayServer.close(force: true));

      final fakeTor = await _MultiHostFakeTor.start(
        dnsMap: {
          'zaptest.example.org': [8, 8, 8, 8],
          'callback.example.net': [9, 9, 9, 9],
        },
        portByIp: {
          '8.8.8.8': discoveryServer.port,
          '9.9.9.9': callbackServer.port,
        },
        portByHost: {
          'callback.example.net': nwcRelayServer.port,
        },
      );
      addTearDown(fakeTor.close);
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );

      final lookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (_) async =>
            fail('Must not perform local DNS in Tor mode'),
        connect: (address, port) {
          expect(address.address, '127.0.0.1');
          expect(port, fakeTor.port);
          return Socket.startConnect(address, port);
        },
        securityContext: _trustedContext(),
        environmentProxy: (_) => 'DIRECT',
      );
      final resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        clock: () => context.wallTime,
      );

      final attempt = GuardedFixtureInput(
        target: note,
        profile: profile,
        request: request,
        expectedSender: request.pubkey,
        amountMsats: 21000,
        network: ZapInvoiceNetwork.bitcoin,
        context: context,
        resolver: resolver,
        callbackLookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        journal: journal,
        nwcConnection: NwcConnection(
          walletPubkey: bip340.getPublicKey(testWalletSecret),
          relays: const ['wss://callback.example.net/nwc'],
          secret: testClientSecret,
        ),
        relayRoute: NwcRelayRoute(
          torService,
          securityContextForTesting: _trustedContext(),
        ),
      );

      expect(
        await owner.start(owner.issue(), attempt),
        GuardedFixtureResult.matchingObservation,
      );
      expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
      expect(attempt.finalGateCalls, 1);
      expect(nwcEvents, hasLength(1));
      expect(fakeTor.resolvedHosts, [
        'zaptest.example.org',
        'callback.example.net',
      ]);
      expect(fakeTor.connectedAddresses, [
        '8.8.8.8:443',
        '9.9.9.9:443',
        'callback.example.net:443',
      ]);
      await _waitReleased(owner);
    },
  );
}
