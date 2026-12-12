import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/blossom.dart';
import 'package:molstr/core/nostr/follow_service.dart';
import 'package:molstr/core/nostr/http_url_policy.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip05.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/nostr_lists.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/reply_spam.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/features/notifications/notifications_page.dart';
import 'package:molstr/features/tools/tools_page.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _certPath = 'test/fixtures/zap_tls/test-cert.pem';
const _keyPath = 'test/fixtures/zap_tls/test-only-key.pem';

SecurityContext _serverContext() => SecurityContext()
  ..useCertificateChain(_certPath)
  ..usePrivateKey(_keyPath);

SecurityContext _trustedContext() =>
    SecurityContext(withTrustedRoots: false)..setTrustedCertificates(_certPath);

class _RealHttpOverrides extends HttpOverrides {}

class _MemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

class _CountingIdentityService extends IdentityService {
  _CountingIdentityService({required super.storage});
  int signCalls = 0;

  @override
  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) async {
    signCalls++;
    return super.signEvent(
      kind: kind,
      content: content,
      tags: tags,
      createdAt: createdAt,
    );
  }
}

class _SlowStragglerRelayService extends RelayService {
  _SlowStragglerRelayService({required this.events});

  final List<NostrEvent> events;
  final Completer<void> releaseSlowRelay = Completer<void>();

  @override
  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async {
    return RelayQueryResult(
      events: events,
      respondingRelays: relays.length,
    );
  }

  @override
  Future<Map<String, String>> publishEvent(
    NostrEvent event,
    List<String> relays, {
    Duration timeout = const Duration(seconds: 5),
    void Function(String relay, String status)? onRelayResult,
  }) async {
    // First relay responds immediately with 'ok'; second relay hangs until
    // releaseSlowRelay completes.
    onRelayResult?.call(relays.first, 'ok');
    await releaseSlowRelay.future;
    onRelayResult?.call(relays.last, 'timeout');
    return <String, String>{
      relays.first: 'ok',
      if (relays.length > 1) relays.last: 'timeout',
    };
  }
}

void main() {
  test(
    'http_url_policy blocks cleartext, private IPs, internal TLDs, fragments, and clearnet .onion',
    () {
      expect(
        normalizeRemoteHttpsUrl(
          'https://Example.COM:443/media/pic.jpg?v=1',
          allowOnion: false,
        ),
        'https://example.com/media/pic.jpg?v=1',
      );
      expect(
        isSafeRemoteMediaUrl('https://cdn.nostr.build/i/abc.jpg',
            allowOnion: false),
        isTrue,
      );

      for (final unsafe in <String>[
        'http://cdn.nostr.build/i/abc.jpg',
        'https://127.0.0.1/avatar.png',
        'https://192.168.1.1/router.png',
        'https://10.0.0.1/internal.png',
        'https://169.254.169.254/latest/meta-data',
        'https://[::1]/avatar.png',
        'https://0x7f000001/avatar.png',
        'https://localhost/avatar.png',
        'https://printer.local/avatar.png',
        'https://nas.home.arpa/avatar.png',
        'https://intranet.corp/avatar.png',
        'https://user:pass@example.com/avatar.png',
        'https://example.com/avatar.png#frag',
        'https://example.com:0/avatar.png',
        'https://mediahiddenservice.onion/avatar.png',
      ]) {
        expect(
          tryNormalizeRemoteHttpsUrl(unsafe, allowOnion: false),
          isNull,
          reason: 'Expected $unsafe to be rejected on clearnet',
        );
      }

      expect(
        tryNormalizeRemoteHttpsUrl(
          'https://mediahiddenservice.onion/avatar.png',
          allowOnion: true,
        ),
        'https://mediahiddenservice.onion/avatar.png',
      );

      // Configured Blossom server allows explicit loopback HTTP for dev, but
      // rejects remote cleartext HTTP and LAN IPs.
      expect(
        normalizeConfiguredHttpsServerUrl(
          'http://127.0.0.1:3000/',
          allowOnion: false,
        ),
        'http://127.0.0.1:3000',
      );
      expect(
        () => normalizeConfiguredHttpsServerUrl(
          'http://blossom.example.com',
          allowOnion: false,
        ),
        throwsFormatException,
      );
      expect(
        () => normalizeConfiguredHttpsServerUrl(
          'https://192.168.1.50:3000',
          allowOnion: false,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'Nip05Verifier blocks SSRF domains without poisoning cache and rejects HTTP redirects',
    () async {
      SharedPreferences.setMockInitialValues({});
      final pubkey = 'a' * 64;
      var httpCalls = 0;

      Nip05Verifier.instance.debugHttpClientFactory = () {
        httpCalls++;
        return HttpClient();
      };
      addTearDown(() {
        Nip05Verifier.instance.debugHttpClientFactory = null;
      });

      for (final badId in <String>[
        'alice@127.0.0.1',
        'alice@192.168.1.1',
        'alice@printer.local',
        'alice@hidden.onion',
        '../etc/passwd@example.com',
      ]) {
        expect(await Nip05Verifier.instance.verify(badId, pubkey), isFalse,
            reason: badId);
      }
      expect(httpCalls, 0);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys().where((k) => k.startsWith(Nip05Verifier.cachePrefix)),
        isEmpty,
      );
    },
  );

  test(
    'BlossomUpload validates server BEFORE signing and rejects redirects, hash mismatch, and unsafe URLs',
    () async {
      SharedPreferences.setMockInitialValues({});
      final identityService = _CountingIdentityService(
        storage: _MemorySecureStorage(),
      );
      await identityService.saveIdentity(
        Nip19.nsecFromHex(List.filled(32, '11').join()),
      );

      for (final unsafeServer in <String>[
        'http://blossom.example.com',
        'https://192.168.1.10',
        'https://blossom.local',
        'https://blossom.onion',
      ]) {
        await expectLater(
          BlossomUpload.upload(
            bytes: const <int>[1, 2, 3],
            filename: 'a.png',
            mimeType: 'image/png',
            server: unsafeServer,
            identityService: identityService,
          ),
          throwsFormatException,
        );
      }
      // Signer was NEVER invoked for any unsafe server!
      expect(identityService.signCalls, 0);

      // Local loopback Blossom server returning 302 redirect, mismatched sha256,
      // SSRF URL, and finally valid HTTPS URL.
      var mode = 'redirect';
      final payload = utf8.encode('hello-blossom');
      final expectedSha = sha256.convert(payload).toString();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        await req.drain<void>();
        if (mode == 'redirect') {
          req.response.statusCode = 302;
          req.response.headers.set('location', 'http://169.254.169.254/steal');
          await req.response.close();
          return;
        }
        if (mode == 'bad_sha') {
          req.response.statusCode = 200;
          req.response.write(jsonEncode({
            'sha256': '0' * 64,
            'url': 'https://cdn.example.com/$expectedSha.png',
          }));
          await req.response.close();
          return;
        }
        if (mode == 'ssrf_url') {
          req.response.statusCode = 200;
          req.response.write(jsonEncode({
            'sha256': expectedSha,
            'url': 'https://127.0.0.1:8080/internal.png',
          }));
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.write(jsonEncode({
          'sha256': expectedSha,
          'url': 'https://cdn.example.com/$expectedSha.png',
        }));
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      HttpClient realClient() => HttpOverrides.runWithHttpOverrides(
            HttpClient.new,
            _RealHttpOverrides(),
          );

      await expectLater(
        BlossomUpload.upload(
          bytes: payload,
          filename: 'a.png',
          mimeType: 'image/png',
          server: baseUrl,
          identityService: identityService,
          clientFactory: realClient,
        ),
        throwsFormatException,
      );

      mode = 'bad_sha';
      await expectLater(
        BlossomUpload.upload(
          bytes: payload,
          filename: 'a.png',
          mimeType: 'image/png',
          server: baseUrl,
          identityService: identityService,
          clientFactory: realClient,
        ),
        throwsFormatException,
      );

      mode = 'ssrf_url';
      await expectLater(
        BlossomUpload.upload(
          bytes: payload,
          filename: 'a.png',
          mimeType: 'image/png',
          server: baseUrl,
          identityService: identityService,
          clientFactory: realClient,
        ),
        throwsException,
      );

      mode = 'ok';
      final uploadedUrl = await BlossomUpload.upload(
        bytes: payload,
        filename: 'a.png',
        mimeType: 'image/png',
        server: baseUrl,
        identityService: identityService,
        clientFactory: realClient,
      );
      expect(uploadedUrl, 'https://cdn.example.com/$expectedSha.png');
    },
  );

  test(
    'ZapProviderHttpsLookup supports public IPv6/NAT64 and encrypted DoH fallback for Android VPN FakeIP & Orbot Automap',
    () async {
      // 1. Public IPv6 & RFC 6052 Well-Known NAT64 classification.
      expect(
        isPublicProviderAddress(InternetAddress('2606:4700::6810:84e5')),
        isTrue,
      );
      expect(
        isPublicProviderAddress(InternetAddress('64:ff9b::681a:066b')),
        isTrue,
      );
      for (final badV6 in <String>[
        '::',
        '::1',
        'fe80::1',
        'fc00::1',
        'fd12:3456:789a::1',
        '2001:db8::1',
        '2001::1',
        '2002:7f00:0001::1',
        '64:ff9b::7f00:0001',
        '64:ff9b::0a00:0001',
        '::ffff:1.1.1.1',
      ]) {
        expect(
          isPublicProviderAddress(InternetAddress(badV6)),
          isFalse,
          reason: 'Expected $badV6 to be rejected',
        );
      }

      // 2. Clearnet with Android VPN FakeIP (10.192.0.5 / 198.18.0.2): falls
      // back to DoH, validates public IP, verifies TLS cert, and connects.
      final origin = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        _serverContext(),
      );
      addTearDown(() => origin.close(force: true));
      origin.listen((req) async {
        req.response.write('{"allowsNostr":true}');
        await req.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final torService = TorProxyService(
        preferences: await SharedPreferences.getInstance(),
      );

      var dohAnswer = <InternetAddress>[InternetAddress('104.26.6.107')];
      final connectedIps = <String>[];
      final clearnetLookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (_) async => <InternetAddress>[
          InternetAddress('10.192.0.5'),
        ],
        dohResolve: (host, {required torProxy, required torPort}) async {
          expect(host, 'zaptest.example.org');
          expect(torProxy, isNull);
          return dohAnswer;
        },
        connect: (address, port) {
          connectedIps.add('${address.address}:$port');
          return Socket.startConnect(InternetAddress.loopbackIPv4, origin.port);
        },
        securityContext: _trustedContext(),
        environmentProxy: (_) => 'DIRECT',
      );

      final res = await clearnetLookup
          .start(Uri.parse('https://zaptest.example.org/.well-known/lnurlp/a'))
          .result;
      expect(res.statusCode, 200);
      expect(res.body, '{"allowsNostr":true}');
      expect(connectedIps, ['104.26.6.107:443']);

      // If DoH itself returns a private IP, lookup MUST fail closed!
      dohAnswer = <InternetAddress>[InternetAddress('10.0.0.8')];
      await expectLater(
        clearnetLookup
            .start(
                Uri.parse('https://zaptest.example.org/.well-known/lnurlp/a'))
            .result,
        throwsA(isA<SocketException>()),
      );

      // 3. Tor mode with Orbot VirtualAddrNetworkIPv4 (10.192.0.42) on 0xF0:
      // tunnels DoH over the Tor proxy without touching local DNS, validates
      // public IP, and issues SOCKS5 CONNECT to the vetted IP.
      final socksServer =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => socksServer.close());
      final socksCommands = <String>[];

      socksServer.listen((client) async {
        final buf = <int>[];
        Socket? upstream;
        Completer<void>? waiter;
        client.listen(
          (data) {
            final target = upstream;
            if (target != null) {
              target.add(data);
              return;
            }
            buf.addAll(data);
            if (waiter != null && !waiter!.isCompleted) waiter!.complete();
          },
          onDone: () {
            upstream?.close();
            if (waiter != null && !waiter!.isCompleted) waiter!.complete();
          },
          onError: (_) {
            upstream?.destroy();
            if (waiter != null && !waiter!.isCompleted) waiter!.complete();
          },
        );
        Future<List<int>> readN(int n) async {
          while (buf.length < n) {
            waiter = Completer<void>();
            await waiter!.future;
          }
          final out = buf.sublist(0, n);
          buf.removeRange(0, n);
          return out;
        }

        final g = await readN(2);
        await readN(g[1]);
        client.add(const <int>[5, 0]);
        await client.flush();

        final h = await readN(4);
        if (h[1] == 0xf0) {
          final len = (await readN(1)).single;
          final host = ascii.decode(await readN(len));
          await readN(2);
          socksCommands.add('RESOLVE:$host');
          // Return Orbot Automap 10.192.0.42
          client.add(const <int>[5, 0, 0, 1, 10, 192, 0, 42, 0, 0]);
          await client.flush();
          await client.close();
        } else if (h[1] == 0x01 && h[3] == 1) {
          final ipBytes = await readN(4);
          final portBytes = await readN(2);
          final ip = ipBytes.join('.');
          final port = (portBytes[0] << 8) | portBytes[1];
          socksCommands.add('CONNECT:$ip:$port');
          final target = await Socket.connect(
            InternetAddress.loopbackIPv4,
            origin.port,
          );
          client.add(const <int>[5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          await client.flush();
          if (buf.isNotEmpty) {
            target.add(List<int>.from(buf));
            buf.clear();
          }
          upstream = target;
          target.listen(
            client.add,
            onDone: () => client.close(),
            onError: (_) => client.destroy(),
          );
        }
      });

      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: socksServer.port,
      );

      var localDnsCalls = 0;
      InternetAddress? observedTorProxyInDoh;
      final torLookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (_) async {
          localDnsCalls++;
          throw StateError('Local DNS must never be called under Tor');
        },
        dohResolve: (host, {required torProxy, required torPort}) async {
          observedTorProxyInDoh = torProxy;
          expect(torPort, socksServer.port);
          return <InternetAddress>[InternetAddress('172.67.72.106')];
        },
        connect: (address, port) => Socket.startConnect(address, port),
        securityContext: _trustedContext(),
        environmentProxy: (_) => 'DIRECT',
      );

      final torRes = await torLookup
          .start(Uri.parse('https://zaptest.example.org/.well-known/lnurlp/a'))
          .result;
      expect(torRes.statusCode, 200);
      expect(torRes.body, '{"allowsNostr":true}');
      expect(localDnsCalls, 0);
      expect(observedTorProxyInDoh?.address, '127.0.0.1');
      expect(socksCommands, [
        'RESOLVE:zaptest.example.org',
        'CONNECT:172.67.72.106:443',
      ]);
    },
  );

  testWidgets(
    'isLikelyReplySpam catches Free ETH Drop / wallet-scan scams and NotificationsPage hides them behind FilterChip',
    (tester) async {
      // Exact real-device spam sample reported by user:
      const ethDropSpam = '💎 Free ETH Drop is LIVE\n'
          'Check if your wallet qualifies for the latest reward pool.\n'
          'Scan wallet: https://ai.evmnest.cc/?ref=gks9p6';
      expect(isLikelyReplySpam(ethDropSpam), isTrue);
      expect(
        isLikelyReplySpam(
          'Sync your wallet now to claim the Season 2 presale voucher: https://drop.example/?ref=abc12',
        ),
        isTrue,
      );
      // Legitimate developer / community replies remain false:
      expect(
        isLikelyReplySpam(
          'Great writeup on liquidity pool design: https://blog.example/post',
        ),
        isFalse,
      );

      SharedPreferences.setMockInitialValues({});
      final mePriv = List.filled(32, '22').join();
      final meEvent = NostrEvent.sign(
        privateKeyHex: mePriv,
        kind: 1,
        content: 'Hello Nostr',
      );
      final spammerPriv = List.filled(32, '33').join();
      final legitPriv = List.filled(32, '44').join();

      final spamReply = NostrEvent.sign(
        privateKeyHex: spammerPriv,
        kind: 1,
        createdAt: 2000,
        tags: [
          ['e', meEvent.id],
          ['p', meEvent.pubkey],
        ],
        content: ethDropSpam,
      );
      final legitReply = NostrEvent.sign(
        privateKeyHex: legitPriv,
        kind: 1,
        createdAt: 1999,
        tags: [
          ['e', meEvent.id],
          ['p', meEvent.pubkey],
        ],
        content: 'Welcome to Nostr!',
      );

      final fakeRelays = _SlowStragglerRelayService(
        events: <NostrEvent>[spamReply, legitReply],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: MolStrTheme.forPreset(MolStrPreset.nightInk, MolStrFont.inter),
          home: Scaffold(
            body: NotificationsPage(
              pubkey: meEvent.pubkey,
              relayService: fakeRelays,
              relays: const <String>['wss://relay.example'],
              loadImages: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Spam filter chip is active by default, hiding the scam notification.
      expect(find.text('Hide likely spam'), findsOneWidget);
      expect(find.textContaining('1 hidden'), findsOneWidget);
      expect(find.byType(InkWell), findsWidgets);

      // Tapping the chip reveals the hidden spam item for user review.
      await tester.tap(find.text('Hide likely spam'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Showing all (1 flagged)'), findsOneWidget);
    },
  );

  test(
    'FollowService.setFollow, NostrListService.toggle, and RelayService single-ID lookup do not stall on a hung straggler relay',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final identityService = IdentityService(storage: _MemorySecureStorage());
      await identityService.saveIdentity(
        Nip19.nsecFromHex(List.filled(32, '55').join()),
      );

      final slowRelayService = _SlowStragglerRelayService(events: const []);
      addTearDown(() {
        if (!slowRelayService.releaseSlowRelay.isCompleted) {
          slowRelayService.releaseSlowRelay.complete();
        }
      });

      final followService = FollowService(
        identityService: identityService,
        relayService: slowRelayService,
        preferences: prefs,
      );
      final listService = NostrListService(
        identityService: identityService,
        relayService: slowRelayService,
        preferences: prefs,
      );

      final sw = Stopwatch()..start();
      final followRes = await followService
          .setFollow(
            target: 'b' * 64,
            follow: true,
            relays: const <String>['wss://fast.example', 'wss://hung.example'],
          )
          .timeout(const Duration(seconds: 1));
      expect(followRes, FollowUpdateResult.published);
      expect(sw.elapsedMilliseconds, lessThan(800));

      sw.reset();
      final bookmarkRes = await listService
          .toggle(
            kind: kBookmarkListKind,
            eventId: 'c' * 64,
            add: true,
            private: true,
            relays: const <String>['wss://fast.example', 'wss://hung.example'],
          )
          .timeout(const Duration(seconds: 1));
      expect(bookmarkRes, ListUpdateResult.published);
      expect(sw.elapsedMilliseconds, lessThan(800));

      // Real local WebSocket test: fast relay delivers target event by ID while
      // hung relay never sends EOSE; queryEvents({'ids': [id], 'limit': 1})
      // returns immediately upon verifying the matching event ID!
      final targetEvent = NostrEvent.sign(
        privateKeyHex: List.filled(32, '66').join(),
        kind: 1,
        content: 'Instant parent thread lookup',
      );

      final fastWsServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final hungWsServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => fastWsServer.close(force: true));
      addTearDown(() => hungWsServer.close(force: true));

      fastWsServer.transform(WebSocketTransformer()).listen((ws) {
        ws.listen((raw) {
          final msg = jsonDecode(raw as String) as List<dynamic>;
          if (msg[0] == 'REQ') {
            final subId = msg[1] as String;
            ws.add(jsonEncode(['EVENT', subId, targetEvent.toJson()]));
            ws.add(jsonEncode(['EOSE', subId]));
          }
        });
      });

      hungWsServer.transform(WebSocketTransformer()).listen((ws) {
        // Accepts WebSocket and ignores REQ (simulating hung relay).
        ws.listen((_) {});
      });

      final realRelayService = HttpOverrides.runWithHttpOverrides(
        () => RelayService(preferences: prefs),
        _RealHttpOverrides(),
      );
      sw.reset();
      final idLookup = await HttpOverrides.runWithHttpOverrides(
        () => realRelayService.queryEvents(
          <String, dynamic>{
            'ids': <String>[targetEvent.id],
            'limit': 1,
          },
          <String>[
            'ws://127.0.0.1:${fastWsServer.port}',
            'ws://127.0.0.1:${hungWsServer.port}',
          ],
        ),
        _RealHttpOverrides(),
      );
      expect(idLookup.events.map((e) => e.id), [targetEvent.id]);
      expect(sw.elapsedMilliseconds, lessThan(1200));
    },
  );

  testWidgets(
    'AndroidManifest disables backup/cleartext and ToolsPage runs native BOLT11 & SQLite self-test',
    (tester) async {
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android:allowBackup="false"'));
      expect(manifest, contains('android:fullBackupContent="false"'));
      expect(
        manifest,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );
      expect(
        manifest,
        contains(
            'android:networkSecurityConfig="@xml/network_security_config"'),
      );
      expect(manifest, contains('android:scheme="lightning"'));
      expect(manifest, contains('android:scheme="monero"'));

      final netSec = File(
        'android/app/src/main/res/xml/network_security_config.xml',
      ).readAsStringSync();
      expect(
        netSec,
        contains('<base-config cleartextTrafficPermitted="false">'),
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final identityService = IdentityService(storage: _MemorySecureStorage());

      await tester.pumpWidget(
        MaterialApp(
          theme: MolStrTheme.forPreset(MolStrPreset.nightInk, MolStrFont.inter),
          home: ToolsPage(
            identityService: identityService,
            relayService: RelayService(preferences: prefs),
            relays: const <String>[],
            preferences: prefs,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Security Runtime Diagnostics'), findsOneWidget);
      await tester.ensureVisible(find.text('Run Self-Test'));
      await tester.pump();
      await tester.tap(find.text('Run Self-Test'));
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.textContaining('BOLT11 FFI verifier: Ready'),
        findsOneWidget,
      );
    },
  );
}
