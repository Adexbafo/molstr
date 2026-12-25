// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/nwc_cipher.dart';
import 'package:molstr/core/payments/nwc_store.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_nwc_journal_continuity.dart';
import 'package:molstr/core/payments/zap_outgoing_payment_coordinator.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_relay_adapter.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:shared_preferences/shared_preferences.dart';

const _discoveryCert = 'test/fixtures/zap_tls/test-cert.pem';
const _discoveryKey = 'test/fixtures/zap_tls/test-only-key.pem';
const _callbackCert = 'test/fixtures/zap_tls/test-callback-cert.pem';
const _callbackKey = 'test/fixtures/zap_tls/test-callback-only-key.pem';

const _senderSecretA =
    '1111111111111111111111111111111111111111111111111111111111111111';
const _senderSecretB =
    '2222222222222222222222222222222222222222222222222222222222222222';
const _recipientSecret =
    '3333333333333333333333333333333333333333333333333333333333333333';
const _walletSecret1 =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _walletSecret2 =
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
const _nwcClientSecret1 =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _nwcClientSecret2 =
    'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';

SecurityContext _serverContext(String cert, String key) => SecurityContext()
  ..useCertificateChain(cert)
  ..usePrivateKey(key);

SecurityContext _trustedContext() => SecurityContext(withTrustedRoots: false)
  ..setTrustedCertificates(_discoveryCert)
  ..setTrustedCertificates(_callbackCert);

// ---------------------------------------------------------------------------
// Minimal pure-Dart secp256k1 ECDSA BOLT11 test-invoice signer (test-only key)
// ---------------------------------------------------------------------------

final BigInt _secpP = BigInt.parse(
  'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F',
  radix: 16,
);
final BigInt _secpN = BigInt.parse(
  'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141',
  radix: 16,
);
final BigInt _secpGx = BigInt.parse(
  '79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798',
  radix: 16,
);
final BigInt _secpGy = BigInt.parse(
  '483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8',
  radix: 16,
);

(BigInt, BigInt)? _ecAdd((BigInt, BigInt)? p1, (BigInt, BigInt)? p2) {
  if (p1 == null) return p2;
  if (p2 == null) return p1;
  final (x1, y1) = p1;
  final (x2, y2) = p2;
  if (x1 == x2) {
    if ((y1 + y2) % _secpP == BigInt.zero) return null;
    final num = (BigInt.from(3) * x1 * x1) % _secpP;
    final den = (BigInt.two * y1).modInverse(_secpP);
    final lam = (num * den) % _secpP;
    final x3 = (lam * lam - BigInt.two * x1) % _secpP;
    final y3 = (lam * (x1 - x3) - y1) % _secpP;
    return (
      x3 < BigInt.zero ? x3 + _secpP : x3,
      y3 < BigInt.zero ? y3 + _secpP : y3
    );
  }
  final num = (y2 - y1) % _secpP;
  final den = ((x2 - x1) % _secpP).modInverse(_secpP);
  final lam = (num * den) % _secpP;
  final x3 = (lam * lam - x1 - x2) % _secpP;
  final y3 = (lam * (x1 - x3) - y1) % _secpP;
  return (
    x3 < BigInt.zero ? x3 + _secpP : x3,
    y3 < BigInt.zero ? y3 + _secpP : y3
  );
}

(BigInt, BigInt) _ecMul(BigInt k, (BigInt, BigInt) point) {
  (BigInt, BigInt)? acc;
  var addend = point;
  var scalar = k;
  while (scalar > BigInt.zero) {
    if (scalar.isOdd) {
      acc = _ecAdd(acc, addend);
    }
    addend = _ecAdd(addend, addend)!;
    scalar >>= 1;
  }
  return acc!;
}

List<int> _bigIntToBytes32(BigInt value) {
  var v = value;
  final out = List<int>.filled(32, 0);
  for (var i = 31; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v >>= 8;
  }
  return out;
}

BigInt _bytesToBigInt(List<int> bytes) =>
    bytes.fold(BigInt.zero, (acc, b) => (acc << 8) | BigInt.from(b));

String _mintSignedBolt11Invoice({
  required String hrp,
  required int timestampSeconds,
  required List<int> paymentHash32,
  required List<int> descriptionHash32,
  int expirySeconds = 3600,
}) {
  // Test-only payee private key 0x01 repeated.
  final privKey = _bytesToBigInt(List<int>.filled(32, 1));
  final (pubX, pubY) = _ecMul(privKey, (_secpGx, _secpGy));
  final compressedPub = <int>[
    pubY.isOdd ? 0x03 : 0x02,
    ..._bigIntToBytes32(pubX),
  ];

  List<int> encodeUint5(int val, int wordCount) {
    final words = List<int>.filled(wordCount, 0);
    var v = val;
    for (var i = wordCount - 1; i >= 0; i--) {
      words[i] = v & 0x1f;
      v >>= 5;
    }
    return words;
  }

  List<int> minUint5(int val) {
    if (val == 0) return [0];
    final words = <int>[];
    var v = val;
    while (v > 0) {
      words.insert(0, v & 0x1f);
      v >>= 5;
    }
    return words;
  }

  List<int> tagField(int tagCode, List<int> fieldWords) {
    final lenWords = encodeUint5(fieldWords.length, 2);
    return <int>[tagCode, ...lenWords, ...fieldWords];
  }

  final pWords =
      Nip19.convertBits(data: paymentHash32, from: 8, to: 5, pad: true);
  final hWords =
      Nip19.convertBits(data: descriptionHash32, from: 8, to: 5, pad: true);
  final sWords = Nip19.convertBits(
    data: List<int>.filled(32, 3),
    from: 8,
    to: 5,
    pad: true,
  );
  final nWords =
      Nip19.convertBits(data: compressedPub, from: 8, to: 5, pad: true);
  final xWords = minUint5(expirySeconds);
  final cWords = minUint5(18);

  final dataWords = <int>[
    ...encodeUint5(timestampSeconds, 7),
    ...tagField(1, pWords), // p: payment_hash
    ...tagField(23, hWords), // h: description_hash
    ...tagField(16, sWords), // s: payment_secret
    ...tagField(
      5,
      const [16, 8, 0],
    ), // '9' (bech32=5): features (var_onion + payment_secret)
    ...tagField(19, nWords), // n: explicit payee pubkey
    ...tagField(6, xWords), // x: expiry
    ...tagField(24, cWords), // c: min_final_cltv_expiry_delta
  ];

  final packedDataBytes =
      Nip19.convertBits(data: dataWords, from: 5, to: 8, pad: true);
  final msgDigest =
      sha256.convert(<int>[...ascii.encode(hrp), ...packedDataBytes]).bytes;
  final z = _bytesToBigInt(msgDigest);

  // Deterministic test-only nonce derived from digest.
  final kBytes = sha256.convert(<int>[0x42, ...msgDigest]).bytes;
  final k = (_bytesToBigInt(kBytes) % (_secpN - BigInt.one)) + BigInt.one;
  final (rx, ry) = _ecMul(k, (_secpGx, _secpGy));
  final r = rx % _secpN;
  var s = (k.modInverse(_secpN) * (z + r * privKey)) % _secpN;
  var recId = (ry.isOdd ? 1 : 0) | (rx >= _secpN ? 2 : 0);
  if (s > (_secpN >> 1)) {
    s = _secpN - s;
    recId ^= 1;
  }

  final sigBytes = <int>[
    ..._bigIntToBytes32(r),
    ..._bigIntToBytes32(s),
    recId,
  ];
  final sigWords = Nip19.convertBits(data: sigBytes, from: 8, to: 5, pad: true);
  return Nip19.encode(hrp, <int>[...dataWords, ...sigWords]);
}

// ---------------------------------------------------------------------------
// In-memory storage & local TLS / SOCKS5 / WebSocket test fixtures
// ---------------------------------------------------------------------------

class _MemoryContinuityStorage implements ZapJournalContinuityStorage {
  String? value;

  @override
  Future<String?> readContinuityId() async => value;

  @override
  Future<void> writeContinuityId(String continuityId) async {
    value = continuityId;
  }
}

class _MemoryNwcSecretStorage implements NwcSecretStorage {
  final Map<String, String> _uris = {};
  final Map<String, String> _modes = {};

  @override
  Future<String?> read(String pubkey) async => _uris[pubkey.toLowerCase()];

  @override
  Future<void> write(String pubkey, String value) async {
    _uris[pubkey.toLowerCase()] = value;
  }

  @override
  Future<void> delete(String pubkey) async {
    _uris.remove(pubkey.toLowerCase());
  }

  @override
  Future<String?> readMode(String pubkey) async => _modes[pubkey.toLowerCase()];

  @override
  Future<void> writeMode(String pubkey, String value) async {
    _modes[pubkey.toLowerCase()] = value;
  }

  @override
  Future<void> deleteMode(String pubkey) async {
    _modes.remove(pubkey.toLowerCase());
  }
}

class _ControllableIdentityService extends IdentityService {
  _ControllableIdentityService({
    required this.activeSecretHex,
    this.beforeSignReturn,
  }) : super(storage: const FlutterSecureStorage());

  String? activeSecretHex;
  Future<void> Function()? beforeSignReturn;
  int signCalls = 0;

  String? get activePubkey =>
      activeSecretHex == null ? null : bip340.getPublicKey(activeSecretHex!);

  @override
  Future<Identity?> currentIdentity() async {
    final secret = activeSecretHex;
    if (secret == null) return null;
    final pk = bip340.getPublicKey(secret);
    return Identity(pubkey: pk, npub: Nip19.npubFromHex(pk));
  }

  @override
  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) async {
    signCalls++;
    final secret = activeSecretHex;
    if (secret == null) {
      throw StateError('No active signer.');
    }
    final signed = NostrEvent.sign(
      privateKeyHex: secret,
      kind: kind,
      content: content,
      tags: tags,
      createdAt: createdAt,
    );
    final hook = beforeSignReturn;
    if (hook != null) {
      await hook();
    }
    return signed;
  }
}

class _LocalTlsProfileRelay {
  _LocalTlsProfileRelay(this.server, this.eventsToServe, this.closeBeforeEose);

  final HttpServer server;
  List<NostrEvent> eventsToServe;
  bool closeBeforeEose;
  int connections = 0;
  final List<WebSocket> _sockets = [];

  int get port => server.port;

  static Future<_LocalTlsProfileRelay> start({
    required SecurityContext context,
    required List<NostrEvent> events,
    bool closeBeforeEose = false,
  }) async {
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    final relay = _LocalTlsProfileRelay(server, events, closeBeforeEose);
    server.listen((req) async {
      relay.connections++;
      final ws = await WebSocketTransformer.upgrade(req);
      relay._sockets.add(ws);
      ws.listen((raw) async {
        final frame = jsonDecode(raw as String) as List<dynamic>;
        if (frame.isNotEmpty && frame[0] == 'REQ') {
          final subId = frame[1] as String;
          if (relay.closeBeforeEose) {
            await ws.close();
            return;
          }
          for (final ev in relay.eventsToServe) {
            ws.add(jsonEncode(['EVENT', subId, ev.toJson()]));
          }
          ws.add(jsonEncode(['EOSE', subId]));
        }
      }, onError: (Object _) {});
    });
    return relay;
  }

  Future<void> close() async {
    for (final s in _sockets) {
      try {
        await s.close();
      } catch (_) {}
    }
    await server.close(force: true);
  }
}

enum _WalletReplyMode {
  validPreimage,
  wrongPreimage,
  silentTimeout,
  earlyUntrustedEventBeforePublish,
}

class _LocalTlsNwcWalletRelay {
  _LocalTlsNwcWalletRelay(this.server, this.walletSecret, this.preimageBytes);

  final HttpServer server;
  String walletSecret;
  List<int> preimageBytes;
  _WalletReplyMode replyMode = _WalletReplyMode.validPreimage;
  int socketsOpened = 0;
  final List<NostrEvent> publishedRequests = [];
  final List<WebSocket> _sockets = [];

  int get port => server.port;

  static Future<_LocalTlsNwcWalletRelay> start({
    required SecurityContext context,
    required String walletSecret,
    required List<int> preimageBytes,
  }) async {
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    final relay = _LocalTlsNwcWalletRelay(server, walletSecret, preimageBytes);
    server.listen((httpReq) async {
      relay.socketsOpened++;
      final ws = await WebSocketTransformer.upgrade(httpReq);
      relay._sockets.add(ws);
      String? subId;
      ws.listen((raw) async {
        final frame = jsonDecode(raw as String) as List<dynamic>;
        if (frame[0] == 'REQ') {
          subId = frame[1] as String;
          if (relay.replyMode ==
              _WalletReplyMode.earlyUntrustedEventBeforePublish) {
            ws.add(jsonEncode(['EVENT', subId, 'forged-early-frame']));
            ws.add(jsonEncode(['EOSE', subId]));
            return;
          }
          ws.add(jsonEncode(['EOSE', subId]));
        } else if (frame[0] == 'EVENT' && subId != null) {
          final event =
              NostrEvent.fromJsonVerified(frame[1] as Map<String, dynamic>)!;
          relay.publishedRequests.add(event);
          if (relay.replyMode == _WalletReplyMode.silentTimeout) {
            return;
          }
          final preimageHex = relay.replyMode == _WalletReplyMode.wrongPreimage
              ? '99' * 32
              : Nip19.bytesToHex(relay.preimageBytes);
          final encrypted = await nip44.Nip44.encryptMessage(
            jsonEncode({
              'result_type': 'pay_invoice',
              'result': {'preimage': preimageHex},
            }),
            relay.walletSecret,
            event.pubkey,
          );
          final reply = NostrEvent.sign(
            privateKeyHex: relay.walletSecret,
            kind: kNwcResponseKind,
            content: encrypted,
            tags: [
              ['p', event.pubkey],
              ['e', event.id],
            ],
          );
          ws.add(jsonEncode(['EVENT', subId, reply.toJson()]));
        }
      }, onError: (Object _) {});
    });
    return relay;
  }

  Future<void> close() async {
    for (final ws in _sockets) {
      try {
        await ws.close();
      } catch (_) {}
    }
    await server.close(force: true);
  }
}

class _FakeTorSocksServer {
  _FakeTorSocksServer(this.server, this.dnsMap, this.portByIp, this.portByHost);

  final ServerSocket server;
  final Map<String, List<int>> dnsMap;
  final Map<String, int> portByIp;
  final Map<String, int> Function() portByHost;
  final List<Socket> _sockets = [];

  int get port => server.port;

  static Future<_FakeTorSocksServer> start({
    required Map<String, List<int>> dnsMap,
    required Map<String, int> portByIp,
    required Map<String, int> Function() portByHost,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _FakeTorSocksServer(server, dnsMap, portByIp, portByHost);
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
          socket.add(const [5, 0]);
          stage = 1;
        }
        if (stage != 1 || buffer.length < 5) return;
        final command = buffer[1];
        final atyp = buffer[3];
        if (command == 0xf0 && atyp == 3) {
          final len = buffer[4];
          if (buffer.length < 7 + len) return;
          final host = ascii.decode(buffer.sublist(5, 5 + len));
          final ip = dnsMap[host];
          if (ip == null) {
            socket.add(const [5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
          } else {
            socket.add(<int>[5, 0, 0, 1, ...ip, 0, 0]);
          }
          stage = 3;
          await socket.flush();
          await socket.close();
          return;
        }
        if (command == 1 && atyp == 1 && buffer.length >= 10) {
          final ip = buffer.sublist(4, 8).join('.');
          final upstreamPort = portByIp[ip];
          if (upstreamPort == null) {
            socket.add(const [5, 5, 0, 1, 0, 0, 0, 0, 0, 0]);
            stage = 3;
            await socket.flush();
            await socket.close();
            return;
          }
          final rem = buffer.sublist(10);
          buffer = [];
          upstream =
              await Socket.connect(InternetAddress.loopbackIPv4, upstreamPort);
          _sockets.add(upstream!);
          upstream!.listen(
            socket.add,
            onDone: socket.destroy,
            onError: (_) => socket.destroy(),
          );
          socket.add(const [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 2;
          if (rem.isNotEmpty) upstream!.add(rem);
          return;
        }
        if (command == 1 && atyp == 3) {
          final len = buffer[4];
          if (buffer.length < 7 + len) return;
          final host = ascii.decode(buffer.sublist(5, 5 + len));
          final targetPort = (buffer[5 + len] << 8) | buffer[6 + len];
          final map = portByHost();
          final upstreamPort = map['$host:$targetPort'] ?? map[host];
          if (upstreamPort == null) {
            socket.add(const [5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
            stage = 3;
            await socket.flush();
            await socket.close();
            return;
          }
          final rem = buffer.sublist(7 + len);
          buffer = [];
          upstream =
              await Socket.connect(InternetAddress.loopbackIPv4, upstreamPort);
          _sockets.add(upstream!);
          upstream!.listen(
            socket.add,
            onDone: socket.destroy,
            onError: (_) => socket.destroy(),
          );
          socket.add(const [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 2;
          if (rem.isNotEmpty) upstream!.add(rem);
        }
      },
      onDone: () => upstream?.destroy(),
      onError: (_) => upstream?.destroy(),
    );
  }

  Future<void> close() async {
    for (final s in _sockets) {
      s.destroy();
    }
    await server.close();
  }
}

void main() {
  const fixedEpoch = 1700000100;
  final baseNow = DateTime.fromMillisecondsSinceEpoch(
    fixedEpoch * 1000,
    isUtc: true,
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides? savedHttpOverrides;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    savedHttpOverrides = HttpOverrides.current;
  });

  tearDown(() {
    HttpOverrides.global = savedHttpOverrides;
  });

  test(
    'explicit integration allowlist and production constructor and uninstalled TorProxyService or unsafe relays fail closed',
    () async {
      final libDir = Directory('lib');
      var coordinatorFileCount = 0;
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          final normalized = entity.path.replaceAll(r'\', '/');
          if (normalized.endsWith(
            'lib/core/payments/zap_outgoing_payment_coordinator.dart',
          )) {
            coordinatorFileCount++;
            continue;
          }
          if ({
            'lib/core/payments/guarded_nwc_runtime.dart',
            'lib/ui/payments/connected_zap_sheet.dart',
          }.contains(normalized)) {
            continue;
          }
          final content = entity.readAsStringSync();
          expect(
            content,
            isNot(contains('zap_outgoing_payment_coordinator.dart')),
            reason:
                '$normalized is outside the explicit coordinator integration allowlist',
          );
          expect(
            content,
            isNot(contains('OutgoingZapPaymentCoordinator')),
            reason:
                '$normalized must use the explicit guarded runtime, not create a payment coordinator',
          );
        }
      }
      expect(coordinatorFileCount, 1);

      // Production constructor fails closed when TorProxyService is not
      // installed as HttpOverrides.global or when configured relays use
      // loopback/IP-literal/.local/.onion-without-Tor hosts.
      final tempDir =
          Directory.systemTemp.createTempSync('molstr_prod_ctor_gate_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: tempDir.path,
        continuityStorage: _MemoryContinuityStorage(),
      );
      final provisioned = await continuity.provisionFirstTime();
      expect(provisioned.status, ZapNwcJournalContinuityStatus.ready);

      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs);
      HttpOverrides.global = null; // Not installed!

      final identity =
          _ControllableIdentityService(activeSecretHex: _senderSecretA);
      final senderPubkey = identity.activePubkey!;
      final nwcStore = NwcStore(secretStorage: _MemoryNwcSecretStorage());
      await nwcStore.save(
        senderPubkey,
        'nostr+walletconnect://${bip340.getPublicKey(_walletSecret1)}'
        '?relay=${Uri.encodeQueryComponent('wss://relay.example.org')}'
        '&secret=$_nwcClientSecret1',
      );

      final prodCoordinator = OutgoingZapPaymentCoordinator(
        identityService: identity,
        nwcStore: nwcStore,
        torProxyService: torService,
        journalContinuity: continuity,
      );
      final target = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 1,
        content: 'note',
        createdAt: fixedEpoch - 10,
      );

      final uninstalledOutcome = await prodCoordinator.execute(
        prodCoordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://relay.example.org'],
          amountMsats: 21000,
        ),
      );
      expect(
        uninstalledOutcome.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        uninstalledOutcome.stopReason,
        OutgoingZapStopReason.routingUnavailable,
      );

      // Install TorProxyService (Tor disabled) and verify IP-literal, .local,
      // ws://, and .onion relays are rejected before any network socket opens.
      torService.install();
      for (final unsafeRelay in const [
        'ws://127.0.0.1:8080',
        'wss://127.0.0.1:8443',
        'wss://relay.local',
        'wss://relay.home.arpa',
      ]) {
        final rejected = await prodCoordinator.execute(
          prodCoordinator.issueAction(),
          OutgoingZapPaymentRequest(
            target: target,
            configuredRelays: [unsafeRelay],
            amountMsats: 21000,
          ),
        );
        expect(
          rejected.status,
          OutgoingZapPaymentStatus.stoppedBeforeReservation,
          reason: 'Expected $unsafeRelay to be rejected by production route',
        );
        expect(rejected.stopReason, OutgoingZapStopReason.invalidInput);
      }

      // .onion configured relay while Tor is disabled fails closed with
      // routingUnavailable.
      final onionConfiguredRejected = await prodCoordinator.execute(
        prodCoordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://abcdefghijklmno2.onion'],
          amountMsats: 21000,
        ),
      );
      expect(
        onionConfiguredRejected.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        onionConfiguredRejected.stopReason,
        OutgoingZapStopReason.routingUnavailable,
      );

      // Unsafe wallet relay (e.g. .home.arpa) with valid configured relay also
      // fails closed before any relay socket opens.
      await nwcStore.save(
        senderPubkey,
        'nostr+walletconnect://${bip340.getPublicKey(_walletSecret1)}'
        '?relay=${Uri.encodeQueryComponent('wss://relay.home.arpa')}'
        '&secret=$_nwcClientSecret1',
      );
      final unsafeWalletOutcome = await prodCoordinator.execute(
        prodCoordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://relay.example.org'],
          amountMsats: 21000,
        ),
      );
      expect(
        unsafeWalletOutcome.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        unsafeWalletOutcome.stopReason,
        OutgoingZapStopReason.walletUnavailableOrChanged,
      );
    },
  );

  test(
    'end-to-end TLS + Tor SOCKS + journal v3 happy path, reconciliation lookup, and cross-wallet duplicate block',
    () async {
      final tempDir =
          Directory.systemTemp.createTempSync('molstr_prod_coord_ok_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final continuityStore = _MemoryContinuityStorage();
      final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: tempDir.path,
        continuityStorage: continuityStore,
      );
      final provisioned = await continuity.provisionFirstTime();
      expect(provisioned.status, ZapNwcJournalContinuityStatus.ready);

      final preimage = List<int>.filled(32, 0x55);
      final paymentHashBytes = sha256.convert(preimage).bytes;
      final paymentHashHex = Nip19.bytesToHex(paymentHashBytes);

      final target = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 1,
        createdAt: fixedEpoch - 20,
        content: 'Hello from recipient',
      );
      final profile = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 0,
        createdAt: fixedEpoch - 10,
        content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
      );

      final relay1 = await _LocalTlsProfileRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        events: [profile],
      );
      final relay2 = await _LocalTlsProfileRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        events: [profile],
      );
      addTearDown(relay1.close);
      addTearDown(relay2.close);

      final discoveryServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        _serverContext(_discoveryCert, _discoveryKey),
      );
      addTearDown(() => discoveryServer.close(force: true));
      discoveryServer.listen((req) async {
        req.response.statusCode = 200;
        req.response.write(
          jsonEncode({
            'callback': 'https://callback.example.net/lnurlp/alice/pay',
            'minSendable': 1000,
            'maxSendable': 100000000,
            'metadata': '[]',
            'allowsNostr': true,
            'nostrPubkey': 'ab' * 32,
          }),
        );
        await req.response.close();
      });

      var mintedInvoice = '';
      final callbackServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        _serverContext(_callbackCert, _callbackKey),
      );
      addTearDown(() => callbackServer.close(force: true));
      callbackServer.listen((req) async {
        final nostrParam = req.uri.queryParameters['nostr']!;
        final descHash = sha256.convert(utf8.encode(nostrParam)).bytes;
        mintedInvoice = _mintSignedBolt11Invoice(
          hrp: 'lnbc210n',
          timestampSeconds: fixedEpoch - 5,
          paymentHash32: paymentHashBytes,
          descriptionHash32: descHash,
        );
        req.response.statusCode = 200;
        req.response.write(jsonEncode({'status': 'OK', 'pr': mintedInvoice}));
        await req.response.close();
      });

      final walletRelay1 = await _LocalTlsNwcWalletRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: _walletSecret1,
        preimageBytes: preimage,
      );
      final walletRelay2 = await _LocalTlsNwcWalletRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: _walletSecret2,
        preimageBytes: preimage,
      );
      addTearDown(walletRelay1.close);
      addTearDown(walletRelay2.close);

      final fakeTor = await _FakeTorSocksServer.start(
        dnsMap: const {
          'zaptest.example.org': [93, 184, 216, 34],
          'callback.example.net': [93, 184, 216, 35],
        },
        portByIp: {
          '93.184.216.34': discoveryServer.port,
          '93.184.216.35': callbackServer.port,
        },
        portByHost: () => {
          'zaptest.example.org:${relay1.port}': relay1.port,
          'zaptest.example.org:${relay2.port}': relay2.port,
          'zaptest.example.org:${walletRelay1.port}': walletRelay1.port,
          'zaptest.example.org:${walletRelay2.port}': walletRelay2.port,
        },
      );
      addTearDown(fakeTor.close);

      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );

      final identity =
          _ControllableIdentityService(activeSecretHex: _senderSecretA);
      final senderPubkey = identity.activePubkey!;
      final nwcSecrets = _MemoryNwcSecretStorage();
      final nwcStore = NwcStore(secretStorage: nwcSecrets);
      final walletPubkey1 = bip340.getPublicKey(_walletSecret1);
      await nwcStore.save(
        senderPubkey,
        'nostr+walletconnect://$walletPubkey1'
        '?relay=${Uri.encodeQueryComponent('wss://zaptest.example.org:${walletRelay1.port}')}'
        '&secret=$_nwcClientSecret1',
      );

      final clientTls = _trustedContext();
      final httpsLookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (_) =>
            throw StateError('Tor mode must not resolve locally'),
        connect: (address, port) {
          expect(address, InternetAddress.loopbackIPv4);
          expect(port, fakeTor.port);
          return Socket.startConnect(address, port);
        },
        securityContext: clientTls,
        environmentProxy: (_) => 'DIRECT',
      );

      final coordinator = OutgoingZapPaymentCoordinator.forTesting(
        identityService: identity,
        nwcStore: nwcStore,
        journalContinuity: continuity,
        isRoutingValid: () =>
            torService.isInstalled &&
            (!torService.config.enabled || torService.isSupported),
        readRoutingGeneration: () => torService.routingGeneration,
        addRoutingListener: torService.addRoutingListener,
        removeRoutingListener: torService.removeRoutingListener,
        isTorEnabled: () => torService.config.enabled,
        relayAdapterFactory: () => ZapRelayAdapter.forTesting(
          connect: (uri) => torService
              .connectCancellableWebSocket(uri, securityContext: clientTls)
              .channel,
          generation: () => torService.routingGeneration,
          addListener: torService.addRoutingListener,
          removeListener: torService.removeRoutingListener,
        ),
        relayRouteFactory: () => NwcRelayRoute(
          torService,
          securityContextForTesting: clientTls,
        ),
        providerLookup: httpsLookup,
        callbackLookup: httpsLookup,
        clock: () => baseNow,
      );

      final configuredRelays = [
        'wss://zaptest.example.org:${relay1.port}',
        'wss://zaptest.example.org:${relay2.port}',
      ];

      final action1 = coordinator.issueAction();
      final outcome1 = await coordinator.execute(
        action1,
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: configuredRelays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
          expectedSenderPubkey: senderPubkey,
          comment: 'Great note!',
        ),
      );

      expect(mintedInvoice, isNotEmpty, reason: 'callbackServer was not hit');
      expect(
        isBolt11SignatureValid(mintedInvoice),
        isTrue,
        reason:
            'mintedInvoice failed molstr_bolt11 verification: $mintedInvoice',
      );
      expect(
        outcome1.status,
        OutgoingZapPaymentStatus.matchingPreimageObserved,
        reason: 'outcome1 stopReason=${outcome1.stopReason}',
      );
      expect(outcome1.reservationCommitted, isTrue);
      expect(outcome1.publicationAttempted, isTrue);
      expect(outcome1.stopReason, isNull);
      expect(walletRelay1.publishedRequests, hasLength(1));

      // Reusing the consumed action fails immediately with alreadyUsed.
      final reuseOutcome = await coordinator.execute(
        action1,
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: configuredRelays,
          amountMsats: 21000,
        ),
      );
      expect(reuseOutcome.status, OutgoingZapPaymentStatus.alreadyUsed);

      // Read-only reconciliation check finds the exact walletPubkey + requestId.
      final recorded = await coordinator.lookupRecordedAttempt(
        paymentHash: paymentHashHex,
      );
      expect(recorded.continuityStatus, ZapNwcJournalContinuityStatus.ready);
      expect(recorded.lookup!.status, ZapNwcJournalLookupStatus.found);
      expect(recorded.lookup!.matchesWallet(walletPubkey1), isTrue);
      expect(
        recorded.lookup!.requestId,
        walletRelay1.publishedRequests.single.id,
      );

      // Switch to a SECOND wallet and attempt again while callback returns an
      // invoice with the SAME paymentHash: must block BEFORE opening any socket
      // to walletRelay2 and keep original walletPubkey1 in the journal.
      final walletPubkey2 = bip340.getPublicKey(_walletSecret2);
      await nwcStore.save(
        senderPubkey,
        'nostr+walletconnect://$walletPubkey2'
        '?relay=${Uri.encodeQueryComponent('wss://zaptest.example.org:${walletRelay2.port}')}'
        '&secret=$_nwcClientSecret2',
      );
      coordinator.notifyWalletChanged();

      final outcomeDup = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: configuredRelays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(outcomeDup.status, OutgoingZapPaymentStatus.duplicateBlocked);
      expect(outcomeDup.reservationCommitted, isFalse);
      expect(outcomeDup.publicationAttempted, isFalse);
      expect(outcomeDup.requiresWalletHistoryCheck, isTrue);
      expect(walletRelay2.socketsOpened, 0);

      final stillOriginal = await coordinator.lookupRecordedAttempt(
        paymentHash: paymentHashHex,
      );
      expect(stillOriginal.lookup!.matchesWallet(walletPubkey1), isTrue);
      expect(stillOriginal.lookup!.matchesWallet(walletPubkey2), isFalse);
    },
  );

  test(
    'native runtime preflight and journal continuity gates fail closed without auto-provisioning',
    () async {
      final tempDir =
          Directory.systemTemp.createTempSync('molstr_prod_coord_gates_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final continuityStore = _MemoryContinuityStorage();
      final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: tempDir.path,
        continuityStorage: continuityStore,
      );
      final identity =
          _ControllableIdentityService(activeSecretHex: _senderSecretA);
      final nwcStore = NwcStore(secretStorage: _MemoryNwcSecretStorage());

      final target = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 1,
        createdAt: fixedEpoch - 20,
        content: 'note',
      );

      var bolt11Status = Bolt11NativeRuntimeStatus.unavailable;
      var sqliteStatus = ZapSqliteRuntimeStatus.ready;

      ZapProviderLookupOperation neverCalledLookup(Uri _) =>
          throw StateError('lookup must not be called');

      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();

      OutgoingZapPaymentCoordinator buildCoord() =>
          OutgoingZapPaymentCoordinator.forTesting(
            identityService: identity,
            nwcStore: nwcStore,
            journalContinuity: continuity,
            isRoutingValid: () => true,
            readRoutingGeneration: () => 0,
            addRoutingListener: (_) {},
            removeRoutingListener: (_) {},
            relayAdapterFactory: () => throw StateError('must not query relay'),
            relayRouteFactory: () => NwcRelayRoute(torService),
            providerLookup: _CallbackOnlyAdapter(onStart: neverCalledLookup),
            callbackLookup: _CallbackOnlyAdapter(onStart: neverCalledLookup),
            bolt11Probe: () => bolt11Status,
            sqliteProbe: () => sqliteStatus,
            clock: () => baseNow,
          );

      // 1. BOLT11 native runtime unavailable -> nativeRuntimeUnavailable.
      final resBolt = await buildCoord().execute(
        buildCoord().issueAction(), // wrong owner test covered separately below
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://relay.example.org'],
          amountMsats: 21000,
        ),
      );
      expect(resBolt.status, OutgoingZapPaymentStatus.alreadyUsed);

      final c1 = buildCoord();
      final r1 = await c1.execute(
        c1.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://relay.example.org'],
          amountMsats: 21000,
        ),
      );
      expect(r1.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(r1.stopReason, OutgoingZapStopReason.nativeRuntimeUnavailable);
      expect(identity.signCalls, 0);

      // 2. SQLite runtime unavailable (e.g., unbundled Android libsqlite3.so).
      bolt11Status = Bolt11NativeRuntimeStatus.ready;
      sqliteStatus = ZapSqliteRuntimeStatus.unavailable;
      final c2 = buildCoord();
      final r2 = await c2.execute(
        c2.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://relay.example.org'],
          amountMsats: 21000,
        ),
      );
      expect(r2.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(r2.stopReason, OutgoingZapStopReason.nativeRuntimeUnavailable);
      expect(
        (await c2.lookupRecordedAttempt(paymentHash: 'aa' * 32))
            .continuityStatus,
        ZapNwcJournalContinuityStatus.unavailable,
      );

      // 3. Uninitialized journal is NEVER auto-provisioned by coordinator.
      sqliteStatus = ZapSqliteRuntimeStatus.ready;
      final c3 = buildCoord();
      final r3 = await c3.execute(
        c3.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://relay.example.org'],
          amountMsats: 21000,
        ),
      );
      expect(r3.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(r3.stopReason, OutgoingZapStopReason.journalUninitialized);
      expect(
          Directory('${tempDir.path}/zap_nwc_journal').existsSync(), isFalse);

      // 4. Provision journal, then delete SQLite file -> continuityBroken!
      expect(
        (await continuity.provisionFirstTime()).status,
        ZapNwcJournalContinuityStatus.ready,
      );
      File('${tempDir.path}/zap_nwc_journal/attempts_v3.sqlite').deleteSync();
      final c4 = buildCoord();
      final r4 = await c4.execute(
        c4.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://relay.example.org'],
          amountMsats: 21000,
        ),
      );
      expect(r4.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(r4.stopReason, OutgoingZapStopReason.journalContinuityBroken);
    },
  );

  test(
    'enforces multi-relay profile freshness, blocks rollback/silent rotation, and permanently blocks oversized kind-0 authors',
    () async {
      final tempDir =
          Directory.systemTemp.createTempSync('molstr_prod_coord_prof_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: tempDir.path,
        continuityStorage: _MemoryContinuityStorage(),
      );
      await continuity.provisionFirstTime();

      final target = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 1,
        createdAt: fixedEpoch - 50,
        content: 'note',
      );
      final profileV1 = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 0,
        createdAt: fixedEpoch - 40,
        content: jsonEncode({'lud16': 'old@zaptest.example.org'}),
      );
      final profileV2 = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 0,
        createdAt: fixedEpoch - 20,
        content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
      );

      final clientTls = _trustedContext();
      final relayOld = await _LocalTlsProfileRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        events: [profileV1],
      );
      final relayNew = await _LocalTlsProfileRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        events: [profileV2],
      );
      addTearDown(relayOld.close);
      addTearDown(relayNew.close);

      final walletRelay = await _LocalTlsNwcWalletRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: _walletSecret1,
        preimageBytes: List<int>.filled(32, 0x77),
      );
      addTearDown(walletRelay.close);

      final fakeTor = await _FakeTorSocksServer.start(
        dnsMap: const {},
        portByIp: const {},
        portByHost: () => {
          'zaptest.example.org:${relayOld.port}': relayOld.port,
          'zaptest.example.org:${relayNew.port}': relayNew.port,
          'zaptest.example.org:${walletRelay.port}': walletRelay.port,
        },
      );
      addTearDown(fakeTor.close);

      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );

      final identity =
          _ControllableIdentityService(activeSecretHex: _senderSecretA);
      final senderPubkey = identity.activePubkey!;
      final nwcStore = NwcStore(secretStorage: _MemoryNwcSecretStorage());
      await nwcStore.save(
        senderPubkey,
        'nostr+walletconnect://${bip340.getPublicKey(_walletSecret1)}'
        '?relay=${Uri.encodeQueryComponent('wss://zaptest.example.org:${walletRelay.port}')}'
        '&secret=$_nwcClientSecret1',
      );

      var providerCalled = false;
      final failIfCalledLookup = _CallbackOnlyAdapter(
        onStart: (_) {
          providerCalled = true;
          throw StateError('provider should not be contacted');
        },
      );

      final coordinator = OutgoingZapPaymentCoordinator.forTesting(
        identityService: identity,
        nwcStore: nwcStore,
        journalContinuity: continuity,
        isRoutingValid: () => true,
        readRoutingGeneration: () => torService.routingGeneration,
        addRoutingListener: torService.addRoutingListener,
        removeRoutingListener: torService.removeRoutingListener,
        isTorEnabled: () => true,
        relayAdapterFactory: () => ZapRelayAdapter.forTesting(
          connect: (uri) => torService
              .connectCancellableWebSocket(uri, securityContext: clientTls)
              .channel,
          generation: () => torService.routingGeneration,
          addListener: torService.addRoutingListener,
          removeListener: torService.removeRoutingListener,
        ),
        relayRouteFactory: () => NwcRelayRoute(
          torService,
          securityContextForTesting: clientTls,
        ),
        providerLookup: failIfCalledLookup,
        callbackLookup: failIfCalledLookup,
        clock: () => baseNow,
      );

      final relays = [
        'wss://zaptest.example.org:${relayOld.port}',
        'wss://zaptest.example.org:${relayNew.port}',
      ];

      // Caller confirmed against stale profileV1 while relayNew serves profileV2:
      // coordinator stops before signing or provider lookup (anti-silent-rotation).
      final rotatedRes = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profileV1,
        ),
      );
      expect(
          rotatedRes.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(
        rotatedRes.stopReason,
        OutgoingZapStopReason.profileUnavailableOrChanged,
      );
      expect(identity.signCalls, 0);
      expect(providerCalled, isFalse);

      // Even if relayNew now hides profileV2 and serves only profileV1, the
      // coordinator retained profileV2 so trying to use profileV1 STILL fails!
      relayNew.eventsToServe = [profileV1];
      final rollbackRes = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profileV1,
        ),
      );
      expect(
        rollbackRes.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        rollbackRes.stopReason,
        OutgoingZapStopReason.profileUnavailableOrChanged,
      );

      // Oversized plausible kind-0 event (>16 KB) permanently blocks author.
      final oversized = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 0,
        createdAt: fixedEpoch - 1,
        content: 'x' * 17000,
      );
      expect(await coordinator.recordObservedProfile(oversized), isFalse);
      final blockedRes = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profileV2,
        ),
      );
      expect(
          blockedRes.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(
        blockedRes.stopReason,
        OutgoingZapStopReason.profileUnavailableOrChanged,
      );
    },
  );

  test(
    'aborts across external signing on signer/wallet/Tor changes and classifies post-reserve/post-publish outcomes as unknown without retry',
    () async {
      final tempDir =
          Directory.systemTemp.createTempSync('molstr_prod_coord_races_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: tempDir.path,
        continuityStorage: _MemoryContinuityStorage(),
      );
      await continuity.provisionFirstTime();

      final target = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 1,
        createdAt: fixedEpoch - 20,
        content: 'note',
      );
      final profile = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 0,
        createdAt: fixedEpoch - 10,
        content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
      );

      final clientTls = _trustedContext();
      final profileRelay = await _LocalTlsProfileRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        events: [profile],
      );
      addTearDown(profileRelay.close);

      var invoiceCounter = 0;
      late final HttpServer callbackServer;
      final discoveryServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        _serverContext(_discoveryCert, _discoveryKey),
      );
      addTearDown(() => discoveryServer.close(force: true));
      discoveryServer.listen((req) async {
        req.response.statusCode = 200;
        req.response.write(
          jsonEncode({
            'callback': 'https://callback.example.net/lnurlp/alice/pay',
            'minSendable': 1000,
            'maxSendable': 100000000,
            'metadata': '[]',
            'allowsNostr': true,
            'nostrPubkey': 'ab' * 32,
          }),
        );
        await req.response.close();
      });

      final mintedHashes = <String>[];
      callbackServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        _serverContext(_callbackCert, _callbackKey),
      );
      addTearDown(() => callbackServer.close(force: true));
      callbackServer.listen((req) async {
        invoiceCounter++;
        final preimage = List<int>.filled(32, invoiceCounter);
        final payHash = sha256.convert(preimage).bytes;
        mintedHashes.add(Nip19.bytesToHex(payHash));
        final nostrParam = req.uri.queryParameters['nostr']!;
        final descHash = sha256.convert(utf8.encode(nostrParam)).bytes;
        final inv = _mintSignedBolt11Invoice(
          hrp: 'lnbc210n',
          timestampSeconds: fixedEpoch - 5,
          paymentHash32: payHash,
          descriptionHash32: descHash,
        );
        req.response.statusCode = 200;
        req.response.write(jsonEncode({'status': 'OK', 'pr': inv}));
        await req.response.close();
      });

      final walletRelay = await _LocalTlsNwcWalletRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        walletSecret: _walletSecret1,
        preimageBytes: List<int>.filled(32, 1),
      );
      addTearDown(walletRelay.close);

      final fakeTor = await _FakeTorSocksServer.start(
        dnsMap: const {
          'zaptest.example.org': [93, 184, 216, 34],
          'callback.example.net': [93, 184, 216, 35],
        },
        portByIp: {
          '93.184.216.34': discoveryServer.port,
          '93.184.216.35': callbackServer.port,
        },
        portByHost: () => {
          'zaptest.example.org:${profileRelay.port}': profileRelay.port,
          'zaptest.example.org:${walletRelay.port}': walletRelay.port,
        },
      );
      addTearDown(fakeTor.close);

      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );

      final identity =
          _ControllableIdentityService(activeSecretHex: _senderSecretA);
      final senderA = identity.activePubkey!;
      final nwcStore = NwcStore(secretStorage: _MemoryNwcSecretStorage());
      final walletUri1 =
          'nostr+walletconnect://${bip340.getPublicKey(_walletSecret1)}'
          '?relay=${Uri.encodeQueryComponent('wss://zaptest.example.org:${walletRelay.port}')}'
          '&secret=$_nwcClientSecret1';
      await nwcStore.save(senderA, walletUri1);

      final httpsLookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (_) =>
            throw StateError('Tor mode must not resolve locally'),
        connect: (address, port) {
          expect(address, InternetAddress.loopbackIPv4);
          expect(port, fakeTor.port);
          return Socket.startConnect(address, port);
        },
        securityContext: clientTls,
        environmentProxy: (_) => 'DIRECT',
      );

      Future<void> Function()? beforeReserveHook;
      Future<void> Function()? afterReserveHook;
      late final OutgoingZapPaymentCoordinator coordinator;
      coordinator = OutgoingZapPaymentCoordinator.forTesting(
        identityService: identity,
        nwcStore: nwcStore,
        journalContinuity: continuity,
        isRoutingValid: () =>
            torService.isInstalled &&
            (!torService.config.enabled || torService.isSupported),
        readRoutingGeneration: () => torService.routingGeneration,
        addRoutingListener: torService.addRoutingListener,
        removeRoutingListener: torService.removeRoutingListener,
        isTorEnabled: () => torService.config.enabled,
        relayAdapterFactory: () => ZapRelayAdapter.forTesting(
          connect: (uri) => torService
              .connectCancellableWebSocket(uri, securityContext: clientTls)
              .channel,
          generation: () => torService.routingGeneration,
          addListener: torService.addRoutingListener,
          removeListener: torService.removeRoutingListener,
        ),
        relayRouteFactory: () => NwcRelayRoute(
          torService,
          securityContextForTesting: clientTls,
        ),
        providerLookup: httpsLookup,
        callbackLookup: httpsLookup,
        beforeJournalReserveForTesting: () async {
          final hook = beforeReserveHook;
          if (hook != null) await hook();
        },
        afterJournalReserveForTesting: () async {
          final hook = afterReserveHook;
          if (hook != null) await hook();
        },
        clock: () => baseNow,
      );

      final relays = ['wss://zaptest.example.org:${profileRelay.port}'];

      // A. Account switches A -> B during external signing -> stops before callback!
      identity.beforeSignReturn = () async {
        identity.activeSecretHex = _senderSecretB;
      };
      final switchedSigner = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(
        switchedSigner.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        switchedSigner.stopReason,
        OutgoingZapStopReason.signerUnavailableOrChanged,
      );
      expect(invoiceCounter, 0);
      expect(walletRelay.socketsOpened, 0);

      // Restore sender A, test A -> B -> A revision bump during signing.
      identity.activeSecretHex = _senderSecretA;
      identity.beforeSignReturn = () async {
        await identity.switchAccount(bip340.getPublicKey(_senderSecretB));
        await identity.switchAccount(bip340.getPublicKey(_senderSecretA));
      };
      final bouncedSigner = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(
        bouncedSigner.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        bouncedSigner.stopReason,
        OutgoingZapStopReason.signerUnavailableOrChanged,
      );

      // B. Wallet encryption mode changes during external signing -> stops!
      identity.beforeSignReturn = () async {
        await nwcStore.saveEncryption(senderA, NwcEncryption.nip04);
      };
      final changedWallet = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(
        changedWallet.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        changedWallet.stopReason,
        OutgoingZapStopReason.walletUnavailableOrChanged,
      );
      await nwcStore.saveEncryption(senderA, NwcEncryption.nip44V2);

      // A different NwcStore instance mutating A -> B -> A still invalidates
      // the production process-wide fence, even if final values look equal.
      identity.beforeSignReturn = () async {
        final other = NwcStore(secretStorage: _MemoryNwcSecretStorage());
        await other.saveEncryption(senderA, NwcEncryption.nip04);
        await other.saveEncryption(senderA, NwcEncryption.nip44V2);
      };
      final bouncedWallet = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(bouncedWallet.status,
          OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(bouncedWallet.stopReason,
          OutgoingZapStopReason.walletUnavailableOrChanged);
      expect(walletRelay.socketsOpened, 0);

      // C. Tor routing generation bumps during external signing -> stops!
      identity.beforeSignReturn = () async {
        await torService.disable();
      };
      final routeChanged = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(
        routeChanged.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(routeChanged.stopReason, OutgoingZapStopReason.routingUnavailable);

      // With Tor now disabled, .onion relay is rejected immediately!
      final onionRejected = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: const ['wss://hiddenrelay234567.onion'],
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(
        onionRejected.status,
        OutgoingZapPaymentStatus.stoppedBeforeReservation,
      );
      expect(
        onionRejected.stopReason,
        OutgoingZapStopReason.routingUnavailable,
      );

      // Re-enable Tor and clear signing hook.
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );
      identity.beforeSignReturn = null;

      // D. Cancellation AFTER journal.reserve commits -> unknownOutcome
      //    (reservationCommitted: true, publicationAttempted: false), zero
      //    NWC socket opened, and permanent reservation recorded in journal!
      late OutgoingZapAction cancelAfterReserveAction;
      afterReserveHook = () async {
        cancelAfterReserveAction.cancel();
      };
      cancelAfterReserveAction = coordinator.issueAction();
      final postReserveCancel = await coordinator.execute(
        cancelAfterReserveAction,
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(postReserveCancel.status, OutgoingZapPaymentStatus.unknownOutcome);
      expect(postReserveCancel.reservationCommitted, isTrue);
      expect(postReserveCancel.publicationAttempted, isFalse);
      expect(postReserveCancel.requiresWalletHistoryCheck, isTrue);
      expect(walletRelay.publishedRequests, isEmpty);
      expect(
        (await coordinator.lookupRecordedAttempt(
                paymentHash: mintedHashes.last))
            .lookup!
            .status,
        ZapNwcJournalLookupStatus.found,
      );
      afterReserveHook = null;

      // E. Early untrusted EVENT on wallet relay before publication ->
      //    unknownOutcome (reservationCommitted: true, publicationAttempted: false).
      walletRelay.replyMode = _WalletReplyMode.earlyUntrustedEventBeforePublish;
      final earlyAbort = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(earlyAbort.status, OutgoingZapPaymentStatus.unknownOutcome);
      expect(earlyAbort.reservationCommitted, isTrue);
      expect(earlyAbort.publicationAttempted, isFalse);
      expect(walletRelay.publishedRequests, isEmpty);

      // F. Wrong preimage from wallet -> unknownOutcome (publicationAttempted: true),
      //    published exactly once with no retry!
      walletRelay.replyMode = _WalletReplyMode.wrongPreimage;
      final wrongPreimage = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(wrongPreimage.status, OutgoingZapPaymentStatus.unknownOutcome);
      expect(wrongPreimage.reservationCommitted, isTrue);
      expect(wrongPreimage.publicationAttempted, isTrue);
      expect(walletRelay.publishedRequests, hasLength(1));

      // G. Silent wallet timeout -> unknownOutcome (publicationAttempted: true),
      //    published at most once more with no retry!
      walletRelay.replyMode = _WalletReplyMode.silentTimeout;
      final silentWallet = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
          walletResponseTimeout: const Duration(milliseconds: 250),
        ),
      );
      expect(silentWallet.status, OutgoingZapPaymentStatus.unknownOutcome);
      expect(silentWallet.reservationCommitted, isTrue);
      expect(silentWallet.publicationAttempted, isTrue);
      expect(walletRelay.publishedRequests, hasLength(2));

      // H. An unavailable reserve acknowledgement cannot establish that no
      // reservation committed (the worker may have lost its reply). Exercise
      // the real reserve-unavailable path without any new production bypass:
      // inject a sidecar only into this disposable test journal after open.
      final journalPath =
          resolveCanonicalZapNwcJournalPath(tempDir.path)!.databasePath;
      final sidecar = File('$journalPath-wal');
      beforeReserveHook = () async {
        sidecar.writeAsStringSync('test-only unavailable reservation');
      };
      late OutgoingZapPaymentOutcome unavailableReservation;
      final unavailableAction = coordinator.issueAction();
      final unavailableRequest = OutgoingZapPaymentRequest(
        target: target,
        configuredRelays: relays,
        amountMsats: 21000,
        expectedRecipientProfile: profile,
      );
      try {
        unavailableReservation = await coordinator.execute(
          unavailableAction,
          unavailableRequest,
        );
      } finally {
        beforeReserveHook = null;
        if (sidecar.existsSync()) sidecar.deleteSync();
      }
      expect(unavailableReservation.status,
          OutgoingZapPaymentStatus.unknownOutcome);
      // False means not confirmed, not proof that the worker did not commit.
      expect(unavailableReservation.reservationCommitted, isFalse);
      expect(unavailableReservation.publicationAttempted, isFalse);
      expect(unavailableReservation.requiresWalletHistoryCheck, isTrue);
      expect(walletRelay.publishedRequests, hasLength(2));
      final callbacksBeforeReuse = invoiceCounter;
      expect(
          (await coordinator.execute(unavailableAction, unavailableRequest))
              .status,
          OutgoingZapPaymentStatus.alreadyUsed);
      expect(invoiceCounter, callbacksBeforeReuse);
      expect(walletRelay.publishedRequests, hasLength(2));
    },
  );

  test(
    'retains active concurrency slot until non-cooperative background work settles',
    () async {
      final tempDir =
          Directory.systemTemp.createTempSync('molstr_prod_coord_slot_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: tempDir.path,
        continuityStorage: _MemoryContinuityStorage(),
      );
      await continuity.provisionFirstTime();

      final signEntered = Completer<void>();
      final releaseSign = Completer<void>();
      final identity = _ControllableIdentityService(
        activeSecretHex: _senderSecretA,
        beforeSignReturn: () async {
          if (!signEntered.isCompleted) signEntered.complete();
          await releaseSign.future;
        },
      );
      final senderPubkey = identity.activePubkey!;
      final nwcStore = NwcStore(secretStorage: _MemoryNwcSecretStorage());
      await nwcStore.save(
        senderPubkey,
        'nostr+walletconnect://${bip340.getPublicKey(_walletSecret1)}'
        '?relay=wss%3A%2F%2Fzaptest.example.org&secret=$_nwcClientSecret1',
      );

      final target = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 1,
        createdAt: fixedEpoch - 20,
        content: 'note',
      );
      final profile = NostrEvent.sign(
        privateKeyHex: _recipientSecret,
        kind: 0,
        createdAt: fixedEpoch - 10,
        content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
      );

      final clientTls = _trustedContext();
      final profileRelay = await _LocalTlsProfileRelay.start(
        context: _serverContext(_discoveryCert, _discoveryKey),
        events: [profile],
      );
      addTearDown(profileRelay.close);

      final fakeTor = await _FakeTorSocksServer.start(
        dnsMap: const {},
        portByIp: const {},
        portByHost: () => {
          'zaptest.example.org:${profileRelay.port}': profileRelay.port,
        },
      );
      addTearDown(fakeTor.close);

      final prefs = await SharedPreferences.getInstance();
      final torService = TorProxyService(preferences: prefs)..install();
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: fakeTor.port,
      );

      final dummyLookup = _CallbackOnlyAdapter(
        onStart: (_) => throw StateError('unexpected'),
      );

      final coordinator = OutgoingZapPaymentCoordinator.forTesting(
        identityService: identity,
        nwcStore: nwcStore,
        journalContinuity: continuity,
        isRoutingValid: () => true,
        readRoutingGeneration: () => torService.routingGeneration,
        addRoutingListener: torService.addRoutingListener,
        removeRoutingListener: torService.removeRoutingListener,
        isTorEnabled: () => true,
        relayAdapterFactory: () => ZapRelayAdapter.forTesting(
          connect: (uri) => torService
              .connectCancellableWebSocket(uri, securityContext: clientTls)
              .channel,
          generation: () => torService.routingGeneration,
          addListener: torService.addRoutingListener,
          removeListener: torService.removeRoutingListener,
        ),
        relayRouteFactory: () => NwcRelayRoute(
          torService,
          securityContextForTesting: clientTls,
        ),
        providerLookup: dummyLookup,
        callbackLookup: dummyLookup,
        clock: () => baseNow,
      );

      final relays = ['wss://zaptest.example.org:${profileRelay.port}'];
      final action1 = coordinator.issueAction();
      final f1 = coordinator.execute(
        action1,
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );

      await signEntered.future;
      expect(coordinator.activeAttempts, 1);

      // Cancel action1 while external sign is stalled: f1 finishes promptly,
      // AND activeAttempts stays 1 until releaseSign completes!
      action1.cancel();
      final out1 = await f1;
      expect(out1.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(coordinator.activeAttempts, 1);

      final busyOut = await coordinator.execute(
        coordinator.issueAction(),
        OutgoingZapPaymentRequest(
          target: target,
          configuredRelays: relays,
          amountMsats: 21000,
          expectedRecipientProfile: profile,
        ),
      );
      expect(busyOut.status, OutgoingZapPaymentStatus.stoppedBeforeReservation);
      expect(busyOut.stopReason, OutgoingZapStopReason.coordinatorBusy);

      releaseSign.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(coordinator.activeAttempts, 0);
    },
  );
}

class _CallbackOnlyAdapter
    implements ZapProviderLookup, ZapInvoiceCallbackLookup {
  _CallbackOnlyAdapter({required this.onStart});

  final ZapProviderLookupOperation Function(Uri) onStart;

  @override
  ZapProviderLookupOperation start(Uri url) => onStart(url);

  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) =>
      onStart(callback);
}
