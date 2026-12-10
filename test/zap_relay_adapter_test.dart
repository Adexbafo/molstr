import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_relay_adapter.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_replay_journal.dart';
import 'package:molstr/core/payments/zap_sqlite_replay_store.dart';
import 'package:molstr/core/payments/zap_verification_workflow.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  NostrEvent sign(String key, int kind,
          {List<List<String>> tags = const [], String content = ''}) =>
      NostrEvent.sign(
          privateKeyHex: key * 32,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: 1700000000);
  final profile = sign('11', 0, content: '{"lud16":"alice@example.org"}');
  final target = sign('11', 1, content: 'note');
  final receipt = sign('22', 9735, tags: [
    ['p', target.pubkey],
    ['e', target.id]
  ]);
  late HttpServer server;
  final sockets = <WebSocket>[];
  late Uri url;
  var generation = 0;
  final listeners = <VoidCallback>{};
  late ZapRelayAdapter adapter;
  late void Function(WebSocket, String, List<dynamic>) respond;
  setUp(() async {
    generation = 0;
    listeners.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = Uri.parse('ws://127.0.0.1:${server.port}');
    adapter = ZapRelayAdapter.forTesting(
        connect: WebSocketChannel.connect,
        generation: () => generation,
        addListener: listeners.add,
        removeListener: listeners.remove);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      socket.listen((raw) {
        final req = jsonDecode(raw as String) as List<dynamic>;
        respond(socket, req[1] as String, req);
      });
    });
  });
  tearDown(() async {
    for (final socket in sockets) {
      await socket.close();
    }
    sockets.clear();
    await server.close(force: true);
  });
  Future<dynamic> run(
          {Duration timeout = const Duration(seconds: 3),
          Iterable<NostrEvent> previous = const []}) =>
      adapter.collect(
          configuredRelays: {url},
          authors: {target.pubkey},
          targetIds: {target.id},
          previousProfiles: previous,
          timeout: timeout);

  test(
      'actual websocket forwards bounded filters and preserves signed observations',
      () async {
    respond = (socket, id, req) {
      expect(req[0], 'REQ');
      expect((req[2] as Map)['limit'], 500);
      expect((req[3] as Map)['limit'], 65);
      socket.add(jsonEncode(['EVENT', id, profile.toJson()]));
      socket.add(jsonEncode(['EVENT', id, receipt.toJson()]));
      socket.add(jsonEncode(['EOSE', id]));
    };
    final result = await run();
    expect(result, isNotNull);
    expect(result.profiles.profiles[target.pubkey]!.id, profile.id);
    expect(result.receipts.single.id, receipt.id);
    expect(listeners, isEmpty);
  });

  for (final failure in [
    'closed',
    'disconnect',
    'bad-id',
    'bad-event',
    'wrong-filter',
    'oversize',
    'truncated'
  ]) {
    test('$failure does not become EOSE or a successful snapshot', () async {
      respond = (socket, id, req) {
        switch (failure) {
          case 'closed':
            socket.add(jsonEncode(['CLOSED', id, 'rejected']));
          case 'disconnect':
            socket.close();
          case 'bad-id':
            socket.add(jsonEncode(['EOSE', 'other']));
          case 'bad-event':
            socket.add(jsonEncode([
              'EVENT',
              id,
              {'kind': 0}
            ]));
          case 'wrong-filter':
            socket.add(jsonEncode(['EVENT', id, target.toJson()]));
          case 'oversize':
            socket.add('x' * 1000001);
          case 'truncated':
            for (var i = 0; i < 65; i++) {
              socket.add(jsonEncode(['EVENT', id, receipt.toJson()]));
            }
            socket.add(jsonEncode(['EOSE', id]));
        }
      };
      expect(await run(), isNull);
      expect(listeners, isEmpty);
    });
  }

  test('a saturated profile filter is unavailable even if the relay sends EOSE',
      () async {
    respond = (socket, id, req) {
      for (var i = 0; i < 500; i++) {
        socket.add(jsonEncode(['EVENT', id, profile.toJson()]));
      }
      socket.add(jsonEncode(['EOSE', id]));
    };
    expect(await run(), isNull);
  });

  test('timeout, explicit cancel, busy and route change fail closed', () async {
    final requests = StreamController<void>.broadcast();
    respond = (socket, id, req) {
      requests.add(null);
    };
    final ready = requests.stream.first;
    final pending = run();
    await ready.timeout(const Duration(seconds: 3));
    expect(await run(timeout: const Duration(milliseconds: 100)), isNull);
    adapter.cancel();
    expect(await pending, isNull);
    final ready2 = requests.stream.first;
    final pending2 = run();
    await ready2.timeout(const Duration(seconds: 3));
    generation++;
    for (final callback in listeners.toList()) {
      callback();
    }
    expect(await pending2, isNull);
    expect(await run(timeout: const Duration(milliseconds: 50)), isNull);
    await requests.close();
    expect(listeners, isEmpty);
  });

  test('bounds prior profiles before opening a websocket', () async {
    var called = false;
    respond = (socket, id, req) {
      called = true;
    };
    expect(await run(previous: List.filled(513, profile)), isNull);
    final huge = NostrEvent(
        id: profile.id,
        pubkey: profile.pubkey,
        createdAt: 0,
        kind: 0,
        content: 'x' * 16385,
        tags: const [],
        sig: profile.sig);
    expect(await run(previous: [huge]), isNull);
    expect(called, isFalse);
  });

  test('production adapter refuses absent Tor service installation', () async {
    SharedPreferences.setMockInitialValues({});
    final routing =
        TorProxyService(preferences: await SharedPreferences.getInstance());
    expect(routing.isInstalled, isFalse);
    final result = await ZapRelayAdapter(routing).collect(
        configuredRelays: {url},
        authors: {target.pubkey},
        targetIds: {target.id});
    expect(result, isNull);
  });
  test(
      'installed production routing uses configured proxy and never falls back direct',
      () async {
    SharedPreferences.setMockInitialValues({});
    final routing =
        TorProxyService(preferences: await SharedPreferences.getInstance());
    final previous = HttpOverrides.current;
    final unavailable =
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = unavailable.port;
    await unavailable.close();
    var directRequests = 0;
    respond = (socket, id, req) {
      directRequests++;
    };
    try {
      routing.install();
      expect(routing.isInstalled, isTrue);
      await routing.save(enabled: true, host: '127.0.0.1', port: port);
      final result = await ZapRelayAdapter(routing).collect(
          configuredRelays: {url},
          authors: {target.pubkey},
          targetIds: {target.id},
          timeout: const Duration(seconds: 2));
      expect(result, isNull);
      expect(directRequests, 0);
      HttpOverrides.global = null;
      expect(routing.isInstalled, isFalse);
    } finally {
      HttpOverrides.global = previous;
    }
  });

  test('installed production routing can collect on a direct connection',
      () async {
    SharedPreferences.setMockInitialValues({});
    final routing =
        TorProxyService(preferences: await SharedPreferences.getInstance());
    final previous = HttpOverrides.current;
    respond = (socket, id, req) {
      socket.add(jsonEncode(['EVENT', id, profile.toJson()]));
      socket.add(jsonEncode(['EOSE', id]));
    };
    try {
      routing.install();
      final result = await ZapRelayAdapter(routing).collect(
          configuredRelays: {url},
          authors: {target.pubkey},
          targetIds: {target.id});
      expect(result?.profiles.profiles[target.pubkey]?.id, profile.id);
    } finally {
      HttpOverrides.global = previous;
    }
  });

  test('all relays must report EOSE, not CLOSED', () async {
    final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final otherSockets = <WebSocket>[];
    other.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      otherSockets.add(socket);
      socket.listen((raw) {
        final req = jsonDecode(raw as String) as List<dynamic>;
        socket.add(jsonEncode(['CLOSED', req[1], 'cannot continue']));
      });
    });
    respond = (socket, id, req) {
      socket.add(jsonEncode(['EOSE', id]));
    };
    try {
      final result = await adapter.collect(
          configuredRelays: {url, Uri.parse('ws://127.0.0.1:${other.port}')},
          authors: {target.pubkey},
          targetIds: {target.id});
      expect(result, isNull);
    } finally {
      for (final socket in otherSockets) {
        await socket.close();
      }
      await other.close(force: true);
    }
  });

  test('timeout aborts a stalled production HTTP upgrade', () async {
    SharedPreferences.setMockInitialValues({});
    final routing =
        TorProxyService(preferences: await SharedPreferences.getInstance());
    final previous = HttpOverrides.current;
    final stall = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final closed = Completer<void>();
    Socket? peer;
    stall.listen((socket) {
      peer = socket;
      socket.listen((_) {}, onDone: () {
        if (!closed.isCompleted) closed.complete();
      }, onError: (_) {
        if (!closed.isCompleted) closed.complete();
      });
    });
    try {
      routing.install();
      final result = await ZapRelayAdapter(routing).collect(
          configuredRelays: {Uri.parse('ws://127.0.0.1:${stall.port}')},
          authors: {target.pubkey},
          targetIds: {target.id},
          timeout: const Duration(milliseconds: 300));
      expect(result, isNull);
      await closed.future.timeout(const Duration(seconds: 3));
    } finally {
      peer?.destroy();
      await stall.close();
      HttpOverrides.global = previous;
    }
  });

  test('actual relay snapshot through worker validation and replay database',
      () async {
    String fixture(String name) =>
        File('test/fixtures/zap_validation/$name').readAsStringSync();
    final note = NostrEvent.fromJsonVerified(
        jsonDecode(fixture('target.json')) as Map<String, dynamic>)!;
    final signedProfile =
        sign('11', 0, content: '{"lud16":"alice@zaptest.example.org"}');
    final signedReceipt = sign('33', 9735, tags: [
      ['p', note.pubkey],
      ['e', note.id],
      ['description', fixture('request.json')],
      ['bolt11', fixture('invoice.txt').trim()],
      ['preimage', '55' * 32]
    ]);
    // The signed invoice was created in 2023; the receipt is signed in its
    // validity interval, rather than relying on the wall clock.
    final historicReceipt = NostrEvent.sign(
        privateKeyHex: '33' * 32,
        kind: 9735,
        content: '',
        tags: signedReceipt.tags,
        createdAt: 1700000100);
    respond = (socket, id, req) {
      socket.add(jsonEncode(['EVENT', id, signedProfile.toJson()]));
      socket.add(jsonEncode(['EVENT', id, historicReceipt.toJson()]));
      socket.add(jsonEncode(['EOSE', id]));
    };
    final snapshot = await adapter.collect(
        configuredRelays: {url}, authors: {note.pubkey}, targetIds: {note.id});
    expect(snapshot, isNotNull);
    final selected = snapshot!.profiles.profiles[note.pubkey]!;
    final resolver = ZapProviderResolver(
        lookup: _ProviderLookup(historicReceipt.pubkey),
        routingGeneration: () => 0);
    final workflow = ZapVerificationWorkflow(
        resolver: resolver,
        routingGeneration: () => 0,
        isCurrentProfile: (p, id) => p == note.pubkey && id == selected.id);
    Future<ZapWorkflowResult> verify() => workflow.inspect(
            inputs: [
              for (final r in snapshot.receipts)
                ZapVerificationInput(
                    receipt: r, target: note, profile: selected)
            ],
            network: ZapInvoiceNetwork.bitcoin,
            now: DateTime.fromMillisecondsSinceEpoch(1800000000000,
                isUtc: true));
    final result = await verify();
    expect(result.status, ZapWorkflowStatus.complete);
    final temporary = await Directory.systemTemp.createTemp('zap-chain-');
    try {
      final store = ZapSqliteReplayStore('${temporary.path}/journal.sqlite');
      expect(await store.initializeNew(), ZapReplayStatus.applied);
      expect(
          (await store.record(result.currentEvidence()!))
              .decisions
              .values
              .single,
          ZapReplayDisposition.firstSeen);
      expect(
          (await store.record((await verify()).currentEvidence()!))
              .decisions
              .values
              .single,
          ZapReplayDisposition.alreadySeen);
    } finally {
      await temporary.delete(recursive: true);
    }
  });
}

class _ProviderLookup implements ZapProviderLookup {
  _ProviderLookup(this.key);
  final String key;
  @override
  ZapProviderLookupOperation start(Uri url) => _ProviderOperation(key);
}

class _ProviderOperation implements ZapProviderLookupOperation {
  _ProviderOperation(String key)
      : result = Future.value(ZapProviderLookupResponse(
            statusCode: 200,
            body: jsonEncode({'allowsNostr': true, 'nostrPubkey': key})));
  @override
  final Future<ZapProviderLookupResponse> result;
  @override
  void cancel() {}
}
