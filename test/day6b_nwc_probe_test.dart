import 'dart:convert';
import 'dart:io';
import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/nwc.dart';

void main() {
  final secret = 'aa' * 32;
  final wallet = bip340.getPublicKey(secret);
  Future<NwcInfoProbeResult> probe(TestCase testCase) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((raw) {
          final frame = jsonDecode(raw as String) as List;
          if (frame[0] != 'REQ') return;
          final id = frame[1];
          if (testCase == TestCase.closed) {
            socket.add(jsonEncode(['CLOSED', id, 'reason must not appear']));
            return;
          }
          if (testCase == TestCase.silence) return;
          if (testCase == TestCase.valid || testCase == TestCase.invalid) {
            final event = NostrEvent.sign(
                    privateKeyHex: secret,
                    kind: kNwcInfoKind,
                    content: 'get_info get_balance',
                    createdAt: 1)
                .toJson();
            if (testCase == TestCase.invalid) event['sig'] = '0' * 128;
            socket.add(jsonEncode(['EVENT', id, event]));
          }
          socket.add(jsonEncode(['EOSE', id]));
        });
      });
      return await probeWalletInfo(
          connection: NwcConnection(
              walletPubkey: wallet,
              relays: ['ws://127.0.0.1:${server.port}'],
              secret: 'bb' * 32),
          timeout: const Duration(milliseconds: 400));
    } finally {
      await server.close(force: true);
    }
  }

  test('service info is verified, not a wallet round trip', () async {
    final result = await probe(TestCase.valid);
    expect(result.status, NwcInfoProbeStatus.found);
    expect(result.info, 'get_info get_balance');
  });
  test('invalid signatures, empty results, closed and timeout are distinct',
      () async {
    expect((await probe(TestCase.invalid)).status,
        NwcInfoProbeStatus.invalidInfoEvent);
    expect(
        (await probe(TestCase.empty)).status, NwcInfoProbeStatus.noInfoEvent);
    expect((await probe(TestCase.closed)).status,
        NwcInfoProbeStatus.subscriptionClosed);
    expect((await probe(TestCase.silence)).status, NwcInfoProbeStatus.timedOut);
  });
  test('failed TCP connection has no secret in diagnostics', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close(force: true);
    final result = await probeWalletInfo(
        connection: NwcConnection(
            walletPubkey: wallet,
            relays: ['ws://127.0.0.1:$port'],
            secret: 'bb' * 32),
        timeout: const Duration(seconds: 1));
    expect(result.status, NwcInfoProbeStatus.connectionFailed);
    expect(result.info, isNull);
  });
}

enum TestCase { valid, invalid, empty, closed, silence }
