import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/bunker_session.dart';
import 'package:molstr/core/nostr/dm_relays.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/live_subscription.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_health.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/nostr/relay_settings.dart' as relay_settings;
import 'package:molstr/core/nostr/relay_url_policy.dart';
import 'package:molstr/core/nostr/user_relays.dart';
import 'package:molstr/features/messages/message_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FixedIdentityService extends IdentityService {
  _FixedIdentityService(this._secretHex)
      : _pubkey = bip340.getPublicKey(_secretHex).toLowerCase();

  final String _secretHex;
  final String _pubkey;

  @override
  Future<Identity?> currentIdentity() async => Identity(
        pubkey: _pubkey,
        npub: Nip19.npubFromHex(_pubkey),
      );

  @override
  Future<String?> currentPublicKeyHex() async => _pubkey;

  @override
  Future<String?> currentNsecHex() async => _secretHex;

  @override
  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) async {
    return NostrEvent.sign(
      privateKeyHex: _secretHex,
      kind: kind,
      content: content,
      tags: tags,
      createdAt: createdAt,
    );
  }
}

class _CapturingRelayService extends RelayService {
  _CapturingRelayService(this.queryResponses);

  final List<NostrEvent> queryResponses;
  final Map<String, List<NostrEvent>> publishedByRelay = {};

  @override
  Future<RelayQueryResult> queryEvents(
    Map<String, dynamic> filter,
    List<String> relays,
  ) async {
    return RelayQueryResult(events: queryResponses, respondingRelays: 1);
  }

  @override
  Future<Map<String, String>> publishEvent(
    NostrEvent event,
    List<String> relays, {
    Duration timeout = const Duration(seconds: 5),
    void Function(String relay, String status)? onRelayResult,
  }) async {
    final out = <String, String>{};
    for (final relay in relays) {
      publishedByRelay.putIfAbsent(relay, () => []).add(event);
      out[relay] = 'ok';
      onRelayResult?.call(relay, 'ok');
    }
    return out;
  }
}

class _SimpleSocks5Proxy {
  _SimpleSocks5Proxy._(this._server, this._targetPortByHost);

  final ServerSocket _server;
  final Map<String, int> _targetPortByHost;
  final List<String> connectedTargets = [];
  final List<Socket> _sockets = [];

  int get port => _server.port;

  static Future<_SimpleSocks5Proxy> start(
    Map<String, int> targetPortByHost,
  ) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _SimpleSocks5Proxy._(server, targetPortByHost);
    server.listen(proxy._handleClient);
    return proxy;
  }

  void _handleClient(Socket client) {
    _sockets.add(client);
    var stage = 0;
    var buffer = <int>[];
    Socket? upstream;

    client.listen(
      (chunk) async {
        if (stage == 2 && upstream != null) {
          upstream!.add(chunk);
          return;
        }
        buffer.addAll(chunk);
        if (stage == 0 && buffer.length >= 3) {
          buffer = buffer.sublist(3);
          client.add(const [0x05, 0x00]);
          stage = 1;
        }
        if (stage != 1 || buffer.length < 5) return;
        final cmd = buffer[1];
        final atyp = buffer[3];
        if (cmd != 0x01) {
          client.add(const [5, 7, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 3;
          await client.close();
          return;
        }
        late final String host;
        late final int port;
        late final List<int> rest;
        if (atyp == 0x01) {
          if (buffer.length < 10) return;
          host = buffer.sublist(4, 8).join('.');
          port = (buffer[8] << 8) | buffer[9];
          rest = buffer.sublist(10);
        } else if (atyp == 0x03) {
          final len = buffer[4];
          if (buffer.length < 7 + len) return;
          host = ascii.decode(buffer.sublist(5, 5 + len));
          port = (buffer[5 + len] << 8) | buffer[6 + len];
          rest = buffer.sublist(7 + len);
        } else {
          client.add(const [5, 8, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 3;
          await client.close();
          return;
        }

        connectedTargets.add('$host:$port');
        final mappedPort =
            _targetPortByHost[host] ?? (host == '127.0.0.1' ? port : null);
        if (mappedPort == null) {
          client.add(const [5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 3;
          await client.close();
          return;
        }
        buffer = [];
        upstream = await Socket.connect(
          InternetAddress.loopbackIPv4,
          mappedPort,
        );
        _sockets.add(upstream!);
        upstream!.listen(
          client.add,
          onDone: client.destroy,
          onError: (_) => client.destroy(),
        );
        client.add(const [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
        stage = 2;
        if (rest.isNotEmpty) upstream!.add(rest);
      },
      onDone: () => upstream?.destroy(),
      onError: (_) => upstream?.destroy(),
    );
  }

  Future<void> close() async {
    for (final s in _sockets) {
      s.destroy();
    }
    await _server.close();
  }
}

void main() {
  HttpOverrides? savedHttpOverrides;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    savedHttpOverrides = HttpOverrides.current;
  });

  tearDown(() {
    HttpOverrides.global = savedHttpOverrides;
  });

  test(
    'relay URL policy blocks SSRF IP literals, internal hosts, credentials, fragments, and clearnet .onion',
    () async {
      // Canonicalization of valid URLs.
      expect(
        normalizeRemoteRelayUrl('  WSS://RELAY.DAMUS.IO:443/  ',
            allowOnion: false),
        'wss://relay.damus.io',
      );
      expect(
        normalizeRemoteRelayUrl('wss://relay.example.org:8443/inbox',
            allowOnion: false),
        'wss://relay.example.org:8443/inbox',
      );
      expect(
        RelayService.normalizeRelayUrl('ws://127.0.0.1:80/'),
        'ws://127.0.0.1',
      );
      expect(
        RelayService.normalizeRelayUrl('ws://[::1]:7777/'),
        'ws://[::1]:7777',
      );
      expect(tryNormalizeConfiguredRelayUrl('ws://127.0.0.1:0'), isNull);

      // .onion gated strictly on allowOnion.
      expect(
        () => normalizeRemoteRelayUrl('wss://abcdefghijklmno2.onion',
            allowOnion: false),
        throwsFormatException,
      );
      expect(
        normalizeRemoteRelayUrl('wss://ABCDEFGHIJKLMNO2.ONION/',
            allowOnion: true),
        'wss://abcdefghijklmno2.onion',
      );

      // Every SSRF / loopback / RFC1918 / link-local / numeric / internal vector
      // is rejected for remote relays and wss:// configured relays.
      const unsafeRemoteVectors = <String>[
        '',
        'http://relay.damus.io',
        'https://relay.damus.io',
        'ws://relay.damus.io',
        'ws://127.0.0.1:7777',
        'ws://localhost:7777',
        'wss://localhost',
        'wss://sub.localhost',
        'wss://127.0.0.1',
        'wss://127.0.0.1:8443',
        'wss://10.0.0.1',
        'wss://172.16.0.1',
        'wss://192.168.1.1',
        'wss://169.254.169.254',
        'wss://100.64.0.1',
        'wss://8.8.8.8',
        'wss://[::1]',
        'wss://[fc00::1]',
        'wss://2130706433',
        'wss://127.1',
        'wss://0x7f.0x00.0x00.0x01',
        'wss://printer.local',
        'wss://router.home.arpa',
        'wss://metadata.internal',
        'wss://nas.lan',
        'wss://host.localdomain',
        'wss://relay.damus.io.',
        'wss://abcdefghijklmno2.onion.',
        'wss://intranet',
        'wss://user:pass@relay.damus.io',
        'wss://relay.damus.io#frag',
        'wss://relay.damus.io/path with space',
        'wss://relay.damus.io:0',
        'wss://relay.damus.io:65536',
      ];

      for (final vector in unsafeRemoteVectors) {
        expect(
          tryNormalizeRemoteRelayUrl(vector, allowOnion: true),
          isNull,
          reason: 'Expected remote policy to reject $vector',
        );
      }

      // Configured relay policy also rejects wss:// IP literals & internal hosts
      // (while preserving explicit ws:// localhost/127.0.0.1/[::1] only).
      for (final vector in unsafeRemoteVectors.where(
        (v) =>
            !v.startsWith('ws://127.0.0.1') && !v.startsWith('ws://localhost'),
      )) {
        expect(
          () => RelayService.normalizeRelayUrl(vector),
          throwsFormatException,
          reason: 'Expected RelayService.normalizeRelayUrl to reject $vector',
        );
        expect(
          () => relay_settings.normalizeRelayUrl(vector),
          throwsFormatException,
          reason: 'Expected relay_settings.normalizeRelayUrl to reject $vector',
        );
      }

      // Oversized (>256 chars) relay URLs are rejected.
      final oversized = 'wss://relay.example.org/${'a' * 250}';
      expect(() => RelayService.normalizeRelayUrl(oversized),
          throwsFormatException);

      // Bunker connection string & connect reject unsafe relays and .onion when
      // Tor is disabled.
      final bunkerPub = 'a' * 64;
      expect(
        () => validateBunkerConnectionString(
          'bunker://$bunkerPub?relay=wss://192.168.1.1&secret=sec',
        ),
        throwsFormatException,
      );
      expect(
        () => validateBunkerConnectionString(
          'bunker://$bunkerPub?relay=wss://relay.local&secret=sec',
        ),
        throwsFormatException,
      );
      validateBunkerConnectionString(
        'bunker://$bunkerPub?relay=wss://abcdefghijklmno2.onion&secret=sec',
      );
      await expectLater(
        NdkBunkerSession.connect(
          'bunker://$bunkerPub?relay=wss://abcdefghijklmno2.onion&secret=sec',
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'NIP-65 (10002) and NIP-17 (10050) untrusted lists drop SSRF/clearnet-.onion relays and block foreign-author DM hijack',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final senderSecret = '11' * 32;
      final partnerSecret = '22' * 32;
      final attackerSecret = '33' * 32;
      final senderPub = bip340.getPublicKey(senderSecret).toLowerCase();
      final partnerPub = bip340.getPublicKey(partnerSecret).toLowerCase();

      // 1) NIP-65 parseRelayListEvent strips loopback, LAN, link-local, internal,
      //    and .onion (when Tor is off), while accepting .onion when allowOnion=true.
      final nip65 = NostrEvent.sign(
        privateKeyHex: partnerSecret,
        kind: kRelayListKind,
        content: '',
        tags: const [
          ['r', 'ws://127.0.0.1:7777'],
          ['r', 'wss://192.168.1.10'],
          ['r', 'wss://169.254.169.254'],
          ['r', 'wss://box.local'],
          ['r', 'wss://router.home.arpa'],
          ['r', 'wss://peerhidden234567.onion'],
          ['r', 'wss://good.example.org/'],
        ],
      );
      final parsedClearnet = parseRelayListEvent(nip65);
      expect(parsedClearnet.readRelays, ['wss://good.example.org']);
      expect(parsedClearnet.writeRelays, ['wss://good.example.org']);

      final parsedTor = parseRelayListEvent(nip65, allowOnion: true);
      expect(
        parsedTor.readRelays,
        ['wss://peerhidden234567.onion', 'wss://good.example.org'],
      );

      // Poisoned SharedPreferences cache entries are scrubbed on read.
      await prefs.setStringList('molstr.relays.user.$partnerPub', const [
        'read\u0001ws://127.0.0.1:9999',
        'read\u0001wss://192.168.1.1',
        'read\u0001wss://peerhidden234567.onion',
        'write\u0001wss://clean.example.org/',
      ]);
      final userRelaySvc = UserRelayService(
        relayService: RelayService(preferences: prefs),
        identityService: _FixedIdentityService(senderSecret),
        preferences: prefs,
      );
      final cached = userRelaySvc.cachedRelayList(partnerPub)!;
      expect(cached.readRelays, isEmpty);
      expect(cached.writeRelays, ['wss://clean.example.org']);

      // 2) Foreign-author NIP-17 (kind 10050) hijack attempt:
      //    An untrusted relay returns a newer kind-10050 signed by attackerSecret
      //    alongside (or instead of) partner's real kind-10050.
      final partnerDmEvent = NostrEvent.sign(
        privateKeyHex: partnerSecret,
        kind: kDmRelayListKind,
        createdAt: 1700000100,
        content: '',
        tags: const [
          ['relay', 'ws://127.0.0.1:4444'],
          ['relay', 'wss://10.0.0.8'],
          ['relay', 'wss://inbox.partner.example/'],
        ],
      );
      final forgedForeignDmEvent = NostrEvent.sign(
        privateKeyHex: attackerSecret,
        kind: kDmRelayListKind,
        createdAt:
            1700009999, // Much newer timestamp, valid signature, WRONG author!
        content: '',
        tags: const [
          ['relay', 'wss://attacker-sink.example'],
        ],
      );

      final relaySvc = _CapturingRelayService([
        forgedForeignDmEvent,
        partnerDmEvent,
      ]);
      final msgSvc = MessageService(
        identityService: _FixedIdentityService(senderSecret),
        relayService: relaySvc,
      );

      final resolvedPartnerRelays = await msgSvc.fetchDmRelayList(
        partnerPub,
        const ['wss://fallback.example.org'],
      );
      expect(resolvedPartnerRelays, ['wss://inbox.partner.example']);

      final sendRes = await msgSvc.sendMessage(
        senderPubkey: senderPub,
        partnerPubkey: partnerPub,
        content: 'Confidential hello',
        relays: const ['wss://fallback.example.org'],
      );
      expect(sendRes.deliveredToPartner, isTrue);
      expect(sendRes.savedForSelf, isTrue);
      expect(relaySvc.publishedByRelay.keys,
          isNot(contains('wss://attacker-sink.example')));
      expect(relaySvc.publishedByRelay['wss://inbox.partner.example'],
          hasLength(1));
      expect(relaySvc.publishedByRelay['wss://fallback.example.org'],
          hasLength(1));
    },
  );

  test(
    'NIP-01 deterministic (created_at, id) replaceable tie-breaking and RelayService author/tag filtering',
    () async {
      final aliceSecret = '44' * 32;
      final mallorySecret = '55' * 32;
      final alicePub = bip340.getPublicKey(aliceSecret).toLowerCase();

      // Mint two distinct valid kind-0 profiles for Alice at the EXACT SAME timestamp.
      final profileA = NostrEvent.sign(
        privateKeyHex: aliceSecret,
        kind: 0,
        createdAt: 1700000500,
        content: jsonEncode({'name': 'Alice Variant A'}),
      );
      final profileB = NostrEvent.sign(
        privateKeyHex: aliceSecret,
        kind: 0,
        createdAt: 1700000500,
        content: jsonEncode({'name': 'Alice Variant B'}),
      );
      expect(profileA.id, isNot(profileB.id));
      final expectedWinnerName = profileA.id.compareTo(profileB.id) < 0
          ? 'Alice Variant A'
          : 'Alice Variant B';

      // Mint two same-timestamp kind-30023 articles with identical 'd' tag.
      final articleA = NostrEvent.sign(
        privateKeyHex: aliceSecret,
        kind: 30023,
        createdAt: 1700000500,
        tags: const [
          ['d', 'post-1'],
          ['title', 'Title A'],
        ],
        content: 'Body A',
      );
      final articleB = NostrEvent.sign(
        privateKeyHex: aliceSecret,
        kind: 30023,
        createdAt: 1700000500,
        tags: const [
          ['d', 'post-1'],
          ['title', 'Title B'],
        ],
        content: 'Body B',
      );
      final expectedArticleId =
          articleA.id.compareTo(articleB.id) < 0 ? articleA.id : articleB.id;

      // Mallory events that an untrusted relay tries to smuggle into Alice's
      // author-filtered feed, profile lookup, and an unrelated thread query.
      final malloryNote = NostrEvent.sign(
        privateKeyHex: mallorySecret,
        kind: 1,
        createdAt: 1700000600,
        content: 'Unrequested author spam',
      );
      final malloryProfile = NostrEvent.sign(
        privateKeyHex: mallorySecret,
        kind: 0,
        createdAt: 1700000600,
        content: jsonEncode({'name': 'Mallory'}),
      );

      final rootNote = NostrEvent.sign(
        privateKeyHex: aliceSecret,
        kind: 1,
        createdAt: 1700000100,
        content: 'Root note',
      );
      final genuineReply = NostrEvent.sign(
        privateKeyHex: aliceSecret,
        kind: 1,
        createdAt: 1700000200,
        tags: [
          ['e', rootNote.id],
        ],
        content: 'Genuine reply',
      );
      final unrelatedReply = NostrEvent.sign(
        privateKeyHex: aliceSecret,
        kind: 1,
        createdAt: 1700000201,
        tags: [
          ['e', 'f' * 64],
        ],
        content: 'Unrelated thread note',
      );

      Future<HttpServer> startOrderServer(bool reverseOrder) async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          final ws = await WebSocketTransformer.upgrade(req);
          ws.listen((raw) {
            final msg = jsonDecode(raw as String) as List<dynamic>;
            if (msg[0] != 'REQ') return;
            final subId = msg[1] as String;
            final filter = msg[2] as Map<String, dynamic>;
            final kinds = (filter['kinds'] as List<dynamic>).cast<int>();

            if (kinds.contains(30023)) {
              final items = reverseOrder
                  ? [articleB, articleA, malloryNote]
                  : [articleA, articleB, malloryNote];
              for (final ev in items) {
                ws.add(jsonEncode(['EVENT', subId, ev.toJson()]));
              }
            } else if (kinds.contains(0)) {
              final items = reverseOrder
                  ? [profileB, profileA, malloryProfile]
                  : [profileA, profileB, malloryProfile];
              for (final ev in items) {
                ws.add(jsonEncode(['EVENT', subId, ev.toJson()]));
              }
            } else if (filter.containsKey('#e')) {
              for (final ev in [genuineReply, unrelatedReply]) {
                ws.add(jsonEncode(['EVENT', subId, ev.toJson()]));
              }
            }
            ws.add(jsonEncode(['EOSE', subId]));
          });
        });
        return server;
      }

      final serverForward = await startOrderServer(false);
      final serverReverse = await startOrderServer(true);
      final svc = RelayService();

      final feed1 = await svc.fetchFeed(
        ['ws://127.0.0.1:${serverForward.port}'],
        authors: [alicePub],
      );
      final feed2 = await svc.fetchFeed(
        ['ws://127.0.0.1:${serverReverse.port}'],
        authors: [alicePub],
      );

      // Unrequested Mallory note & profile were dropped; same winner regardless of order!
      expect(feed1.notes, isEmpty);
      expect(feed2.notes, isEmpty);
      expect(feed1.profiles.keys, [alicePub]);
      expect(feed2.profiles.keys, [alicePub]);
      expect(feed1.profiles[alicePub]!.name, expectedWinnerName);
      expect(feed2.profiles[alicePub]!.name, expectedWinnerName);
      expect(feed1.articles.single.id, expectedArticleId);
      expect(feed2.articles.single.id, expectedArticleId);

      // Thread query keeps only genuineReply referencing rootNote.id.
      final thread = await svc.fetchThread(
        rootNote.id,
        ['ws://127.0.0.1:${serverForward.port}'],
      );
      expect(thread.notes.map((n) => n.id), [genuineReply.id]);
    },
  );

  test(
    'TorProxyService, RelayService, LiveSubscription, and RelayHealthService block clearnet .onion and abort/reconnect on routing changes',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();

      // 1) While Tor is disabled, .onion fails closed across HttpClient,
      //    connectInstalledWebSocket, RelayHealthService, and RelayService.
      final httpClient = HttpClient();
      addTearDown(() => httpClient.close(force: true));
      await expectLater(
        httpClient.getUrl(Uri.parse('https://hiddenservice234567.onion/')),
        throwsA(isA<SocketException>()),
      );
      expect(
        () => TorProxyService.connectInstalledWebSocket(
          Uri.parse('wss://hiddenservice234567.onion'),
        ),
        throwsA(isA<SocketException>()),
      );

      final healthDisabled = await RelayHealthService().measure(
        'wss://hiddenservice234567.onion',
      );
      expect(healthDisabled.ok, isFalse);
      expect(healthDisabled.error, 'Requires Tor');

      final healthUnsafeIp = await RelayHealthService().measure(
        'wss://192.168.1.1',
      );
      expect(healthUnsafeIp.ok, isFalse);
      expect(healthUnsafeIp.error, 'Invalid URL');

      // 2) RelayService.publishEvent does NOT send bogus ['CLOSE', event.id]
      //    frames, and RelayService.queryEvents aborts + discards partial events
      //    if Tor routing changes mid-query (also accepting const filter maps).
      final relayFrames = <List<dynamic>>[];
      final queryStarted = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final sampleNote = NostrEvent.sign(
        privateKeyHex: '66' * 32,
        kind: 1,
        createdAt: 1700000900,
        content: 'Routing continuity check',
      );

      server.listen((req) async {
        final ws = await WebSocketTransformer.upgrade(req);
        ws.listen((raw) {
          final frame = jsonDecode(raw as String) as List<dynamic>;
          relayFrames.add(frame);
          if (frame[0] == 'EVENT') {
            final ev = frame[1] as Map<String, dynamic>;
            ws.add(jsonEncode(['OK', ev['id'], true, '']));
          } else if (frame[0] == 'REQ') {
            final subId = frame[1] as String;
            // Deliver one valid event BEFORE EOSE, then stall so we can flip Tor!
            ws.add(jsonEncode(['EVENT', subId, sampleNote.toJson()]));
            if (!queryStarted.isCompleted) queryStarted.complete();
          }
        });
      });

      final relayService = RelayService(preferences: prefs);
      final loopbackUrl = 'ws://127.0.0.1:${server.port}';

      final pubRes = await relayService.publishEvent(sampleNote, [loopbackUrl]);
      expect(pubRes[loopbackUrl], 'ok');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        relayFrames.where((f) => f[0] == 'CLOSE'),
        isEmpty,
        reason: 'publishEvent must not send NIP-01 CLOSE with an event id',
      );

      final socksProxy = await _SimpleSocks5Proxy.start({
        '127.0.0.1': server.port,
      });
      addTearDown(socksProxy.close);

      // Start a query with a const filter map, wait until 1 partial event arrives,
      // then enable Tor mid-query -> query must abort and discard partial events!
      final inFlightQuery = relayService.queryEvents(
        const {
          'kinds': [1],
          'limit': 10
        },
        [loopbackUrl],
      );
      await queryStarted.future.timeout(const Duration(seconds: 3));
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: socksProxy.port,
      );

      final abortedQueryResult =
          await inFlightQuery.timeout(const Duration(seconds: 3));
      expect(abortedQueryResult.reachedRelay, isFalse);
      expect(abortedQueryResult.events, isEmpty);

      // 3) LiveSubscription: while Tor is disabled, .onion relay is blocked
      //    without SOCKS/clearnet leak; when Tor is enabled, LiveSubscription
      //    immediately tears down clearnet sockets and connects via SOCKS5!
      await torService.disable();
      final liveEvents = <NostrEvent>[];
      final liveStatuses = <String>[];

      final liveServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => liveServer.close(force: true));
      final liveRelayNote = NostrEvent.sign(
        privateKeyHex: '77' * 32,
        kind: 1,
        createdAt: 1700001000,
        content: 'Delivered after Tor switch',
      );
      final initialLiveRequest = Completer<void>();
      final torConnectedCompleter = Completer<void>();
      final liveDelivery = Completer<void>();
      var liveReqCount = 0;
      liveServer.listen((req) async {
        final ws = await WebSocketTransformer.upgrade(req);
        ws.listen((raw) {
          final frame = jsonDecode(raw as String) as List<dynamic>;
          if (frame[0] == 'REQ') {
            liveReqCount++;
            if (!torService.config.enabled && !initialLiveRequest.isCompleted) {
              initialLiveRequest.complete();
            }
            if (torService.config.enabled) {
              ws.add(jsonEncode(['EVENT', frame[1], liveRelayNote.toJson()]));
              if (!torConnectedCompleter.isCompleted) {
                torConnectedCompleter.complete();
              }
            }
          }
        });
      });

      final liveProxy = await _SimpleSocks5Proxy.start({
        '127.0.0.1': liveServer.port,
      });
      addTearDown(liveProxy.close);

      final live = LiveSubscription(
        relays: [
          'ws://127.0.0.1:${liveServer.port}',
          'wss://livehidden234567.onion',
        ],
        filter: const {
          'kinds': [1]
        },
        onEvent: (ev, _) {
          liveEvents.add(ev);
          if (!liveDelivery.isCompleted) liveDelivery.complete();
        },
        onStatus: (relay, status) => liveStatuses.add('$relay -> $status'),
      );
      addTearDown(live.close);
      live.start();

      // Synchronize on the actual initial REQ, not a machine-speed-dependent
      // sleep. The blocked .onion status is emitted synchronously by start().
      await initialLiveRequest.future.timeout(const Duration(seconds: 3));
      expect(
        liveStatuses,
        contains('wss://livehidden234567.onion -> blocked by routing policy'),
      );
      expect(liveReqCount, 1);
      expect(liveEvents, isEmpty);

      // Flip Tor ON -> LiveSubscription aborts old clearnet socket and reconnects
      // through liveProxy immediately!
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: liveProxy.port,
      );
      await torConnectedCompleter.future.timeout(const Duration(seconds: 3));
      // A server send is not a verified client delivery. Worker startup and
      // validation must finish before the exact event/routing assertions below.
      // Missing delivery still fails this test within a bounded interval.
      await liveDelivery.future.timeout(const Duration(seconds: 5));
      expect(liveEvents.map((e) => e.id), [liveRelayNote.id]);
      expect(
        liveProxy.connectedTargets,
        contains('127.0.0.1:${liveServer.port}'),
      );

      // 4) Clearing HttpOverrides.global invalidates activeInstalledService so
      //    stale TorProxyService state is not misreported as installed.
      HttpOverrides.global = null;
      expect(TorProxyService.activeInstalledService, isNull);
      expect(TorProxyService.isTorRoutingActive, isFalse);
    },
  );
}
