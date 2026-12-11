// ignore_for_file: experimental_member_use
// Loopback-only transport regression. No invoice or wallet is real.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;

const _wallet =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _client =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';

typedef _OnSubscription = Future<void> Function(
    WebSocket socket, String subscription, Map<String, dynamic> filter);
typedef _OnRequest = Future<void> Function(
    WebSocket socket, String subscription, NostrEvent request);

class _Relay {
  _Relay._(this.server, this.onSubscription, this.onRequest);
  final HttpServer server;
  final _OnSubscription onSubscription;
  final _OnRequest onRequest;
  final sockets = <WebSocket>[];
  final requests = <NostrEvent>[];
  final requestReceived = Completer<void>();

  static Future<_Relay> start({
    required _OnSubscription onSubscription,
    required _OnRequest onRequest,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final relay = _Relay._(server, onSubscription, onRequest);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      relay.sockets.add(socket);
      String? subscription;
      socket.listen((raw) async {
        final frame = jsonDecode(raw as String) as List<dynamic>;
        if (frame[0] == 'REQ') {
          subscription = frame[1] as String;
          await relay.onSubscription(
              socket, subscription!, frame[2] as Map<String, dynamic>);
        } else if (frame[0] == 'EVENT') {
          final request =
              NostrEvent.fromJsonVerified(frame[1] as Map<String, dynamic>);
          if (request == null || subscription == null) return;
          relay.requests.add(request);
          if (!relay.requestReceived.isCompleted) {
            relay.requestReceived.complete();
          }
          await relay.onRequest(socket, subscription!, request);
        }
      }, onError: (Object _) {});
    });
    return relay;
  }

  String get url => 'ws://127.0.0.1:${server.port}';

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }
}

Future<Map<String, dynamic>> _response(String requestId,
    {String resultType = 'pay_invoice'}) async {
  final clientPubkey = bip340.getPublicKey(_client);
  final content = await nip44.Nip44.encryptMessage(
    jsonEncode({
      'result_type': resultType,
      'result': {'preimage': '55' * 32},
    }),
    _wallet,
    clientPubkey,
  );
  return NostrEvent.sign(
    privateKeyHex: _wallet,
    kind: kNwcResponseKind,
    content: content,
    tags: [
      ['p', clientPubkey],
      ['e', requestId],
    ],
  ).toJson();
}

Future<void> _ignoreRequest(WebSocket _, String __, NostrEvent ___) async {}
Future<void> _ordinarySubscription(
    WebSocket socket, String subscription, Map<String, dynamic> _) async {
  socket.add(jsonEncode(['EOSE', subscription]));
}

NwcConnection _connection(List<_Relay> relays) => NwcConnection(
      walletPubkey: bip340.getPublicKey(_wallet),
      relays: relays.map((relay) => relay.url).toList(),
      secret: _client,
    );

Future<void> _respondToRequest(
    WebSocket socket, String subscription, NostrEvent request) async {
  final response = await _response(request.id);
  socket.add(jsonEncode(['EVENT', subscription, response]));
}

void main() {
  test('signed early reply blocks publication and fallback, keeps reservation',
      () async {
    final temp = Directory.systemTemp.createTempSync('nwc-early-');
    const continuityId =
        '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20';
    final journal = ZapNwcAttemptJournal(
      '${temp.path}/journal.sqlite',
      continuityId: continuityId,
    );
    expect(await journal.initializeNew(), ZapNwcJournalResult.created);
    String? reservedId;
    var gateCalls = 0;
    final control = NwcPublicationControl();
    final first = await _Relay.start(
      onSubscription: (socket, sub, filter) async {
        final id = (filter['#e'] as List).single as String;
        // These two frames are delivered in order, with no test delay between
        // them. Latching must precede signature/decryption work or EOSE.
        final response = await _response(id);
        socket.add(jsonEncode(['EVENT', sub, response]));
        socket.add(jsonEncode(['EOSE', sub]));
      },
      onRequest: _ignoreRequest,
    );
    final second = await _Relay.start(
      onSubscription: _ordinarySubscription,
      onRequest: _ignoreRequest,
    );
    try {
      final conn = _connection([first, second]);
      await expectLater(
        sendNwcRequest(
          connection: conn,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: {'invoice': 'not-a-real-invoice'},
          publicationControl: control,
          relayRoute: NwcRelayRoute.loopbackForTesting(),
          beforePublish: (id) async {
            reservedId = id;
            return await journal.reserve(
                  network: ZapInvoiceNetwork.bitcoin,
                  paymentHash: _hash,
                  walletPubkey: conn.walletPubkey,
                  requestId: id,
                ) ==
                ZapNwcJournalResult.reserved;
          },
          beforePublicationAttempt: () {
            gateCalls++;
            return true;
          },
        ),
        throwsA(isA<NwcUnexpectedEarlyResponse>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(first.requests, isEmpty);
      expect(second.sockets, isEmpty);
      expect(control.publicationAttempted, isFalse);
      expect(gateCalls, 0);
      final found = await ZapNwcAttemptJournal(
        journal.path,
        continuityId: continuityId,
      ).lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash);
      expect(found.status, ZapNwcJournalLookupStatus.found);
      expect(found.walletPubkey, conn.walletPubkey);
      expect(found.requestId, reservedId);
      expect(
          await ZapNwcAttemptJournal(
            journal.path,
            continuityId: continuityId,
          ).reserve(
              network: ZapInvoiceNetwork.bitcoin,
              paymentHash: _hash,
              walletPubkey: 'ee' * 32,
              requestId: '34' * 32),
          ZapNwcJournalResult.duplicate);
    } finally {
      await first.close();
      await second.close();
      temp.deleteSync(recursive: true);
    }
  });

  for (final earlyFrame in <Object?>[
    null,
    'not-an-event-object',
    {'id': 'invalid', 'sig': 'not-a-signature'},
  ]) {
    test(
        'untrusted early subscription EVENT fails closed: ${earlyFrame.runtimeType}',
        () async {
      final relay = await _Relay.start(
        onSubscription: (socket, sub, _) async {
          // Even a missing/invalid event object blocks; this is a documented
          // availability trade-off, not authentication or proof of payment.
          socket.add(jsonEncode(earlyFrame == null
              ? ['EVENT', sub]
              : ['EVENT', sub, earlyFrame]));
          socket.add(jsonEncode(['EOSE', sub]));
        },
        onRequest: _ignoreRequest,
      );
      addTearDown(relay.close);
      await expectLater(
        sendNwcRequest(
          connection: _connection([relay]),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: {'invoice': 'not-a-real-invoice'},
          publicationControl: NwcPublicationControl(),
          beforePublish: (_) async => true,
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute.loopbackForTesting(),
        ),
        throwsA(isA<NwcUnexpectedEarlyResponse>()),
      );
      expect(relay.requests, isEmpty);
    });
  }

  test('old relay early EVENT stops a pending fallback subscription promptly',
      () async {
    late WebSocket firstSocket;
    late String firstSubscription;
    final first = await _Relay.start(
      onSubscription: (socket, sub, _) async {
        firstSocket = socket;
        firstSubscription = sub;
        socket.add(jsonEncode(['CLOSED', sub, 'fixture closed']));
      },
      onRequest: _ignoreRequest,
    );
    final second = await _Relay.start(
      onSubscription: (_, __, ___) async {
        // The first connection remains open after CLOSED. Its early candidate
        // arrives while the second relay is subscribed and withholding EOSE.
        firstSocket.add(jsonEncode(['EVENT', firstSubscription, {}]));
      },
      onRequest: _ignoreRequest,
    );
    try {
      await expectLater(
        sendNwcRequest(
          connection: _connection([first, second]),
          relayService: RelayService(),
          method: 'pay_invoice',
          params: {'invoice': 'not-a-real-invoice'},
          publicationControl: NwcPublicationControl(),
          beforePublish: (_) async => true,
          beforePublicationAttempt: () => true,
          relayRoute: NwcRelayRoute.loopbackForTesting(),
        ).timeout(const Duration(seconds: 2)),
        throwsA(isA<NwcUnexpectedEarlyResponse>()),
      );
      expect(first.requests, isEmpty);
      expect(second.requests, isEmpty);
      expect(second.sockets, hasLength(1));
    } finally {
      await first.close();
      await second.close();
    }
  });

  test('EVENT for another subscription is ignored; ordinary reply succeeds',
      () async {
    final relay = await _Relay.start(
      onSubscription: (socket, sub, _) async {
        socket.add(jsonEncode(['EVENT', 'unrelated-subscription', {}]));
        socket.add(jsonEncode(['EOSE', sub]));
      },
      onRequest: _respondToRequest,
    );
    addTearDown(relay.close);
    final result = await sendNwcRequest(
      connection: _connection([relay]),
      relayService: RelayService(),
      method: 'pay_invoice',
      params: {'invoice': 'not-a-real-invoice'},
      publicationControl: NwcPublicationControl(),
      beforePublish: (_) async => true,
      beforePublicationAttempt: () => true,
      relayRoute: NwcRelayRoute.loopbackForTesting(),
      overallTimeout: const Duration(seconds: 3),
    );
    expect(relay.requests, hasLength(1));
    expect(result?.success, isTrue);
  });

  for (final method in ['get_info', 'get_balance']) {
    test('read-only $method keeps its existing early-response behavior',
        () async {
      final relay = await _Relay.start(
        onSubscription: (socket, sub, filter) async {
          final id = (filter['#e'] as List).single as String;
          final response = await _response(id, resultType: method);
          socket.add(jsonEncode(['EVENT', sub, response]));
          socket.add(jsonEncode(['EOSE', sub]));
        },
        onRequest: _ignoreRequest,
      );
      addTearDown(relay.close);
      final result = await sendNwcRequest(
        connection: _connection([relay]),
        relayService: RelayService(),
        method: method,
        overallTimeout: const Duration(seconds: 3),
      );
      await relay.requestReceived.future.timeout(const Duration(seconds: 3));
      expect(relay.requests, hasLength(1));
      expect(result?.success, isTrue);
      expect(result?.resultType, method);
    });
  }
}
