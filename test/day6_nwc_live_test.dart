// ignore_for_file: experimental_member_use

import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;

void main() {
  final walletSecret = 'aa' * 32;
  final walletPubkey = bip340.getPublicKey(walletSecret);
  final clientSecret = 'bb' * 32;

  test('subscribes before publishing and receives an immediate ephemeral reply',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final order = <String>[];
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      String? subscriptionId;
      socket.listen((raw) async {
        final frame = jsonDecode(raw as String) as List;
        if (frame[0] == 'REQ') {
          order.add('REQ');
          // Exact request-id filtering is enough; a 'since' tied to the
          // phone clock can exclude a valid response from a slower wallet clock.
          expect((frame[2] as Map).containsKey('since'), isFalse);
          subscriptionId = frame[1] as String;
          socket.add(jsonEncode(['EOSE', subscriptionId]));
        } else if (frame[0] == 'EVENT') {
          order.add('EVENT');
          final request =
              NostrEvent.fromJsonVerified(frame[1] as Map<String, dynamic>)!;
          if (subscriptionId == null) {
            return; // relay never stores ephemeral replies
          }
          final encrypted = await nip44.Nip44.encryptMessage(
            jsonEncode({
              'result_type': 'get_info',
              'result': {
                'methods': ['get_balance']
              }
            }),
            walletSecret,
            request.pubkey,
          );
          final reply = NostrEvent.sign(
            privateKeyHex: walletSecret,
            kind: kNwcResponseKind,
            content: encrypted,
            tags: [
              ['p', request.pubkey],
              ['e', request.id]
            ],
          );
          final fakeEncrypted = await nip44.Nip44.encryptMessage(
            jsonEncode({
              'result_type': 'get_info',
              'result': {
                'methods': ['forged']
              }
            }),
            walletSecret,
            request.pubkey,
          );
          final forged = NostrEvent.sign(
            privateKeyHex: walletSecret,
            kind: kNwcResponseKind,
            content: fakeEncrypted,
            tags: [
              ['p', request.pubkey],
              ['e', request.id]
            ],
          ).toJson()
            ..['sig'] = '0' * 128;
          socket.add(jsonEncode(['EVENT', subscriptionId, forged]));
          socket.add(jsonEncode(['EVENT', subscriptionId, reply.toJson()]));
        }
      });
    });
    final connection = NwcConnection(
        walletPubkey: walletPubkey,
        relays: ['ws://127.0.0.1:${server.port}'],
        secret: clientSecret);
    final result = await sendNwcRequest(
        connection: connection,
        relayService: RelayService(),
        method: 'get_info',
        overallTimeout: const Duration(seconds: 3));
    expect(order, ['REQ', 'EVENT']);
    expect(result?.success, isTrue);
    expect(result?.result['methods'], ['get_balance']);
  });

  test(
      'a silent wallet produces an unknown result without republishing payment',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var published = 0;
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) {
        final frame = jsonDecode(raw as String) as List;
        if (frame[0] == 'REQ') socket.add(jsonEncode(['EOSE', frame[1]]));
        if (frame[0] == 'EVENT') published++;
      });
    });
    final connection = NwcConnection(
        walletPubkey: walletPubkey,
        relays: ['ws://127.0.0.1:${server.port}'],
        secret: clientSecret);
    final result = await sendNwcRequest(
        connection: connection,
        relayService: RelayService(),
        method: 'pay_invoice',
        params: const {'invoice': 'test-only'},
        publicationControl: NwcPublicationControl(),
        beforePublish: (_) async => true,
        beforePublicationAttempt: () => true,
        relayRoute: NwcRelayRoute.loopbackForTesting(),
        overallTimeout: const Duration(milliseconds: 400));
    expect(result, isNull);
    expect(published, 1);
  });
  test('closed subscription does not publish a payment', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var published = 0;
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) {
        final frame = jsonDecode(raw as String) as List;
        if (frame[0] == 'REQ') {
          socket.add(jsonEncode(['CLOSED', frame[1], 'blocked']));
        }
        if (frame[0] == 'EVENT') published++;
      });
    });
    final connection = NwcConnection(
        walletPubkey: walletPubkey,
        relays: ['ws://127.0.0.1:${server.port}'],
        secret: clientSecret);
    await expectLater(
        sendNwcRequest(
            connection: connection,
            relayService: RelayService(),
            method: 'pay_invoice',
            params: const {'invoice': 'test-only'},
            publicationControl: NwcPublicationControl(),
            beforePublish: (_) async => true,
            beforePublicationAttempt: () => true,
            relayRoute: NwcRelayRoute.loopbackForTesting(),
            overallTimeout: const Duration(seconds: 1)),
        throwsA(isA<NwcRequestUnavailable>().having((e) => e.problem, 'problem',
            NwcRequestProblem.subscriptionClosed)));
    expect(published, 0);
  });
}
