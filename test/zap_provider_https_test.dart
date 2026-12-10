import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/lnurl.dart';
import 'package:molstr/core/payments/zap_outgoing_invoice_inspection.dart';
import 'package:molstr/core/payments/zap_outgoing_request_inspection.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_validation_candidate.dart';
import 'package:molstr/core/payments/zap_verification_workflow.dart';
import 'package:shared_preferences/shared_preferences.dart';

const certPath = 'test/fixtures/zap_tls/test-cert.pem';
const keyPath = 'test/fixtures/zap_tls/test-only-key.pem';
final providerUrl =
    Uri.parse('https://zaptest.example.org/.well-known/lnurlp/alice');

SecurityContext serverContext() => SecurityContext()
  ..useCertificateChain(certPath)
  ..usePrivateKey(keyPath);
SecurityContext trustedContext() =>
    SecurityContext(withTrustedRoots: false)..setTrustedCertificates(certPath);

Future<TorProxyService> routing() async {
  SharedPreferences.setMockInitialValues({});
  return TorProxyService(preferences: await SharedPreferences.getInstance());
}

Future<HttpServer> server(FutureOr<void> Function(HttpRequest) handler) async {
  final result = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4, 0, serverContext());
  result.listen((request) async {
    await handler(request);
  });
  return result;
}

void main() {
  test('rejects private, reserved, mapped and IPv6 addresses', () {
    for (final address in [
      '0.1.2.3',
      '10.1.2.3',
      '100.64.1.2',
      '127.0.0.1',
      '169.254.169.254',
      '172.16.1.1',
      '172.31.1.1',
      '192.0.0.9',
      '192.0.2.1',
      '192.88.99.1',
      '192.168.1.1',
      '198.18.1.1',
      '198.51.100.1',
      '203.0.113.1',
      '224.0.0.1',
      '255.255.255.255',
      '::1',
      '::ffff:127.0.0.1',
      '2001:4860:4860::8888'
    ]) {
      expect(isPublicProviderIPv4(InternetAddress(address)), isFalse,
          reason: address);
    }
    for (final address in [
      '1.1.1.1',
      '8.8.8.8',
      '9.9.9.9',
      '100.63.1.1',
      '100.128.1.1',
      '172.15.1.1',
      '172.32.1.1'
    ]) {
      expect(isPublicProviderIPv4(InternetAddress(address)), isTrue,
          reason: address);
    }
  });

  test('pins a public DNS result and checks TLS hostname', () async {
    final origin = await server((request) async {
      expect(request.uri.path, '/.well-known/lnurlp/alice');
      request.response.write('{"allowsNostr":true}');
      await request.response.close();
    });
    addTearDown(() => origin.close(force: true));
    final service = await routing();
    final connections = <String>[];
    var dnsCalls = 0;
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (host) async {
        dnsCalls++;
        return [InternetAddress('8.8.8.8')];
      },
      connect: (address, port) {
        connections.add('${address.address}:$port');
        return Socket.startConnect(InternetAddress.loopbackIPv4, origin.port);
      },
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final response = await lookup.start(providerUrl).result;
    expect(response.statusCode, 200);
    expect(response.body, '{"allowsNostr":true}');
    expect(connections, ['8.8.8.8:443']);
    expect(dnsCalls, 1);
    final badHost =
        Uri.parse('https://wrong.example.org/.well-known/lnurlp/alice');
    await expectLater(lookup.start(badHost).result, throwsA(anything));
  });

  test('rejects an untrusted server certificate', () async {
    final origin = await server((request) async => request.response.close());
    addTearDown(() => origin.close(force: true));
    final service = await routing();
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async => [InternetAddress('8.8.8.8')],
      connect: (_, __) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, origin.port),
      securityContext: SecurityContext(withTrustedRoots: false),
      environmentProxy: (_) => 'DIRECT',
    );
    await expectLater(lookup.start(providerUrl).result, throwsA(anything));
  });

  test('blocks bad DNS answers, unsafe URLs and system proxies before connect',
      () async {
    final service = await routing();
    var connections = 0;
    var dnsCalls = 0;
    ZapProviderHttpsLookup lookup(List<InternetAddress> answers,
            {String proxy = 'DIRECT'}) =>
        ZapProviderHttpsLookup.forTesting(
          routing: service,
          resolveHost: (_) async {
            dnsCalls++;
            return answers;
          },
          connect: (address, port) {
            connections++;
            return Socket.startConnect(address, port);
          },
          securityContext: null,
          environmentProxy: (_) => proxy,
        );
    for (final answers in [
      <InternetAddress>[],
      [InternetAddress('127.0.0.1')],
      [InternetAddress('8.8.8.8'), InternetAddress('10.0.0.1')],
      [InternetAddress('::1')],
      List.filled(17, InternetAddress('8.8.8.8')),
    ]) {
      await expectLater(
          lookup(answers).start(providerUrl).result, throwsA(anything));
    }
    await expectLater(
        lookup([InternetAddress('8.8.8.8')], proxy: 'PROXY 127.0.0.1:8080')
            .start(providerUrl)
            .result,
        throwsA(anything));
    for (final bad in [
      'http://zaptest.example.org/.well-known/lnurlp/a',
      'https://127.0.0.1/.well-known/lnurlp/a',
      'https://zaptest.example.org:444/.well-known/lnurlp/a',
      'https://zaptest.example.org/.well-known/lnurlp/a?redirect=x',
      'https://x.local/.well-known/lnurlp/a'
    ]) {
      await expectLater(
          lookup([InternetAddress('8.8.8.8')]).start(Uri.parse(bad)).result,
          throwsA(anything));
    }
    expect(connections, 0);
    expect(dnsCalls, 5);
  });

  test('never follows redirects or accepts oversized/compressed responses',
      () async {
    var requests = 0;
    final origin = await server((request) async {
      requests++;
      switch (request.uri.pathSegments.last) {
        case 'redirect':
          request.response.statusCode = 302;
          request.response.headers.set('Location', 'https://127.0.0.1/secret');
        case 'large':
          request.response.write('x' * 16385);
        case 'compressed':
          request.response.headers.set('Content-Encoding', 'gzip');
          request.response.add([0, 1, 2]);
      }
      await request.response.close();
    });
    addTearDown(() => origin.close(force: true));
    final service = await routing();
    final lookup = ZapProviderHttpsLookup.forTesting(
        routing: service,
        resolveHost: (_) async => [InternetAddress('8.8.8.8')],
        connect: (_, __) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, origin.port),
        securityContext: trustedContext(),
        environmentProxy: (_) => 'DIRECT');
    Uri url(String name) =>
        Uri.parse('https://zaptest.example.org/.well-known/lnurlp/$name');
    expect((await lookup.start(url('redirect')).result).statusCode, 302);
    await expectLater(lookup.start(url('large')).result, throwsA(anything));
    await expectLater(
        lookup.start(url('compressed')).result, throwsA(anything));
    expect(requests, 3);
  });

  test('switching Tor on cancels an in-flight direct request', () async {
    final received = Completer<void>();
    final release = Completer<void>();
    final origin = await server((request) async {
      received.complete();
      await release.future;
      try {
        await request.response.close();
      } catch (_) {}
    });
    addTearDown(() {
      if (!release.isCompleted) release.complete();
      return origin.close(force: true);
    });
    final service = await routing();
    final lookup = ZapProviderHttpsLookup.forTesting(
        routing: service,
        resolveHost: (_) async => [InternetAddress('8.8.8.8')],
        connect: (_, __) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, origin.port),
        securityContext: trustedContext(),
        environmentProxy: (_) => 'DIRECT');
    final op = lookup.start(providerUrl);
    final result = expectLater(op.result, throwsA(anything));
    await received.future.timeout(const Duration(seconds: 3));
    await service.save(enabled: true, host: '127.0.0.1', port: 9050);
    await result.timeout(const Duration(seconds: 3));
  });

  test('Tor resolves remotely and CONNECTs only to the vetted IP', () async {
    final origin = await server((request) async {
      request.response.write('via tor');
      await request.response.close();
    });
    final proxy = await FakeTor.start(origin.port);
    addTearDown(() => origin.close(force: true));
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    var localDns = 0;
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async {
        localDns++;
        throw StateError('Target must not be locally resolved');
      },
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final result = await lookup
        .start(providerUrl)
        .result
        .timeout(const Duration(seconds: 5));
    expect(result.body, 'via tor');
    expect(localDns, 0);
    expect(proxy.resolvedHosts, ['zaptest.example.org']);
    expect(proxy.connectedAddresses, ['8.8.8.8:443']);
  });

  test('signed profile, Tor transport and cache work together', () async {
    var requests = 0;
    final origin = await server((request) async {
      requests++;
      request.response
          .write(jsonEncode({'allowsNostr': true, 'nostrPubkey': 'ab' * 32}));
      await request.response.close();
    });
    final proxy = await FakeTor.start(origin.port);
    addTearDown(() => origin.close(force: true));
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async =>
          throw StateError('Target must not be locally resolved'),
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final cache = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => service.routingGeneration);
    final profile = NostrEvent.sign(
      privateKeyHex: '11' * 32,
      kind: 0,
      content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
    );
    expect(
        await cache.resolve(profile: profile, recipientPubkey: profile.pubkey),
        'ab' * 32);
    expect(
        await cache.resolve(profile: profile, recipientPubkey: profile.pubkey),
        'ab' * 32);
    expect(requests, 1);
    expect(proxy.resolvedHosts, ['zaptest.example.org']);
    expect(proxy.connectedAddresses, ['8.8.8.8:443']);
  });

  test('full receipt chain through pinned HTTPS and fake Tor', () async {
    final target = NostrEvent.fromJsonVerified(jsonDecode(
            File('test/fixtures/zap_validation/target.json').readAsStringSync())
        as Map<String, dynamic>)!;
    final description =
        File('test/fixtures/zap_validation/request.json').readAsStringSync();
    final invoice = File('test/fixtures/zap_validation/invoice.txt')
        .readAsStringSync()
        .trim();
    final receipt = NostrEvent.sign(
        privateKeyHex: '33' * 32,
        kind: 9735,
        createdAt: 1700000100,
        content: '',
        tags: [
          ['p', target.pubkey],
          ['e', target.id],
          ['description', description],
          ['bolt11', invoice],
          ['preimage', '55' * 32],
        ]);
    var requests = 0;
    final origin = await server((request) async {
      requests++;
      expect(request.uri.path, '/.well-known/lnurlp/alice');
      request.response.write(
          jsonEncode({'allowsNostr': true, 'nostrPubkey': receipt.pubkey}));
      await request.response.close();
    });
    final proxy = await FakeTor.start(origin.port);
    addTearDown(() => origin.close(force: true));
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    var localDns = 0;
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async {
        localDns++;
        throw StateError('DNS leak');
      },
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => service.routingGeneration);
    final profile = NostrEvent.sign(
        privateKeyHex: '11' * 32,
        kind: 0,
        createdAt: 1700000000,
        content: jsonEncode({'lud16': 'alice@zaptest.example.org'}));
    Future<ZapValidationCandidate?> check() => inspectZapValidationCandidate(
          receipt: receipt,
          target: target,
          recipientProfile: profile,
          resolver: resolver,
          routingGeneration: () => service.routingGeneration,
          isCurrentProfile: (pubkey, id) =>
              pubkey == target.pubkey && id == profile.id,
          expectedNetwork: ZapInvoiceNetwork.bitcoin,
          now: DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true),
        );
    final result = await check().timeout(const Duration(seconds: 5));
    expect(result, isNotNull);
    expect(result!.providerPubkey, receipt.pubkey);
    expect((await check())?.paymentHash, result.paymentHash);
    final batch = await ZapVerificationWorkflow(
        resolver: resolver,
        routingGeneration: () => service.routingGeneration,
        isCurrentProfile: (pubkey, id) =>
            pubkey == target.pubkey && id == profile.id).inspect(
        inputs: [
          ZapVerificationInput(
              receipt: receipt, target: target, profile: profile)
        ],
        network: ZapInvoiceNetwork.bitcoin,
        now: DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true));
    expect(batch.status, ZapWorkflowStatus.complete);
    expect(batch.currentAggregate()!.entries.single.paymentHash,
        result.paymentHash);
    expect(requests, 1);
    expect(localDns, 0);
    expect(proxy.resolvedHosts, ['zaptest.example.org']);
    expect(proxy.connectedAddresses, ['8.8.8.8:443']);
  });

  test('cancellation closes a stalled Tor lookup without local DNS fallback',
      () async {
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<Socket>();
    proxy.listen((socket) => accepted.complete(socket));
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    var localDns = 0;
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async {
        localDns++;
        throw StateError('DNS leak');
      },
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: null,
      environmentProxy: (_) => 'DIRECT',
    );
    final op = lookup.start(providerUrl);
    final failure = expectLater(op.result, throwsA(anything));
    final socket = await accepted.future.timeout(const Duration(seconds: 3));
    addTearDown(socket.destroy);
    op.cancel();
    await failure.timeout(const Duration(seconds: 3));
    expect(localDns, 0);
  });

  test('cancellation closes a stalled Tor CONNECT', () async {
    final proxy = await FakeTor.start(0, stallConnect: true);
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async => throw StateError('DNS leak'),
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: null,
      environmentProxy: (_) => 'DIRECT',
    );
    final op = lookup.start(providerUrl);
    final result = expectLater(op.result, throwsA(anything));
    await proxy.connectSeen.future.timeout(const Duration(seconds: 3));
    op.cancel();
    await result.timeout(const Duration(seconds: 3));
    expect(proxy.connectedAddresses, ['8.8.8.8:443']);
  });

  test('Tor transport refuses TLS hostname mismatch', () async {
    final origin = await server((request) async => request.response.close());
    final proxy = await FakeTor.start(origin.port);
    addTearDown(() => origin.close(force: true));
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async => throw StateError('DNS leak'),
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final wrong = Uri.parse('https://wrong.example.org/.well-known/lnurlp/a');
    await expectLater(
        lookup.start(wrong).result.timeout(const Duration(seconds: 5)),
        throwsA(anything));
  });

  test('Tor private resolution and unsupported RESOLVE fail without CONNECT',
      () async {
    for (final private in [true, false]) {
      final proxy = await FakeTor.start(0,
          privateResolution: private, rejectResolve: !private);
      final service = await routing();
      await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
      final lookup = ZapProviderHttpsLookup.forTesting(
          routing: service,
          resolveHost: (_) async => throw StateError('DNS leak'),
          connect: (address, port) => Socket.startConnect(address, port),
          securityContext: null,
          environmentProxy: (_) => 'DIRECT');
      await expectLater(
          lookup.start(providerUrl).result.timeout(const Duration(seconds: 5)),
          throwsA(anything));
      expect(proxy.connectedAddresses, isEmpty);
      await proxy.close();
    }
  });
  test(
      'signed request through fake provider and callback to invoice inspection',
      () async {
    const dir = 'test/fixtures/zap_validation';
    final note = NostrEvent.fromJsonVerified(
        jsonDecode(File('$dir/target.json').readAsStringSync())
            as Map<String, dynamic>)!;
    final request = NostrEvent.fromJsonVerified(
        jsonDecode(File('$dir/request.json').readAsStringSync())
            as Map<String, dynamic>)!;
    final profile = NostrEvent.sign(
      privateKeyHex: '11' * 32,
      kind: 0,
      createdAt: 1700000001,
      content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
    );
    final now =
        DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);
    final snapshot = inspectOutgoingZapRequest(
      target: note,
      recipientProfile: profile,
      zapRequest: request,
      expectedSenderPubkey: request.pubkey,
      expectedMsats: 21000,
      now: now,
    );
    expect(snapshot, isNotNull);
    var calls = 0;
    final invoice = File('$dir/invoice.txt').readAsStringSync().trim();
    final origin = await server((incoming) async {
      calls++;
      if (incoming.uri.path == '/.well-known/lnurlp/alice') {
        incoming.response.write(jsonEncode({
          'callback': 'https://zaptest.example.org/callback',
          'minSendable': 1000,
          'maxSendable': 1000000,
          'metadata': '[]',
          'allowsNostr': true,
          'nostrPubkey': 'ab' * 32,
        }));
      } else {
        expect(incoming.uri.path, '/callback');
        expect(incoming.uri.queryParameters['amount'], '21000');
        expect(
            incoming.uri.queryParameters['nostr'], snapshot!.exactRequestJson);
        incoming.response.write(jsonEncode({'pr': invoice}));
      }
      await incoming.response.close();
    });
    addTearDown(() => origin.close(force: true));
    final service = await routing();
    final transport = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async => [InternetAddress('8.8.8.8')],
      connect: (_, __) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, origin.port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final provider = await transport.start(snapshot!.providerUri).result;
    final params = LnurlPayParams.fromJson(
        jsonDecode(provider.body) as Map<String, dynamic>);
    expect(params.allowsNostr, isTrue);
    validateAmountMsats(snapshot.amountMsats, params);
    final callback = await transport
        .startInvoiceCallback(
          callback: Uri.parse(params.callback),
          amountMsats: snapshot.amountMsats,
          requestJson: snapshot.exactRequestJson,
        )
        .result;
    final returned =
        (jsonDecode(callback.body) as Map<String, dynamic>)['pr'] as String;
    final evidence = inspectOutgoingZapInvoice(
      invoice: returned,
      expectedMsats: snapshot.amountMsats,
      requestJson: snapshot.exactRequestJson,
      expectedNetwork: ZapInvoiceNetwork.bitcoin,
      now: now,
    );
    expect(evidence, isNotNull);
    expect(calls, 2);
    // All credentials, events, TLS and network are test-only. This does not
    // authorize payment, prove recipient identity or establish profile freshness.
  });

  test('invoice callback URL preserves exact request and existing parameters',
      () {
    const request = '{"kind":9734,"content":"space + snowman ☃"}';
    final callback =
        Uri.parse('https://zaptest.example.org/cb?token=test&multi=a&multi=b');
    final url = buildZapInvoiceCallbackUri(
        callback: callback, amountMsats: 21000, requestJson: request);
    expect(url.scheme, 'https');
    expect(url.path, '/cb');
    expect(url.queryParametersAll['multi'], ['a', 'b']);
    expect(url.queryParameters['token'], 'test');
    expect(url.queryParameters['amount'], '21000');
    expect(url.queryParameters['nostr'], request);
  });

  test('invoice callback rejects unsafe destinations and parameter conflicts',
      () {
    for (final value in [
      'http://zaptest.example.org/cb',
      'http://127.0.0.1/cb',
      'https://127.0.0.1/cb',
      'https://[::1]/cb',
      'https://zaptest.example.org:444/cb',
      'https://name@zaptest.example.org/cb',
      'https://zaptest.example.org/cb#fragment',
      'https://example.local/cb',
      'https://zaptest.example.org/cb?amount=2',
      'https://zaptest.example.org/cb?NOSTR=conflict',
      'https://zaptest.example.org/cb?%61mount=2',
      'https://zaptest.example.org/%00',
      'https://zaptest.example.org/cb?x=%0A',
    ]) {
      expect(
          () => buildZapInvoiceCallbackUri(
              callback: Uri.parse(value),
              amountMsats: 21000,
              requestJson: '{}'),
          throwsFormatException,
          reason: value);
    }
    final good = Uri.parse('https://zaptest.example.org/cb');
    for (final amount in [0, -1, 2100000000000000001]) {
      expect(
          () => buildZapInvoiceCallbackUri(
              callback: good, amountMsats: amount, requestJson: '{}'),
          throwsFormatException);
    }
    for (final request in ['', 'x' * 16385, '☃' * 6000]) {
      expect(
          () => buildZapInvoiceCallbackUri(
              callback: good, amountMsats: 1, requestJson: request),
          throwsFormatException);
    }
  });

  test('invoice callback pins DNS, checks TLS and sends the exact query',
      () async {
    const description = '{"kind":9734,"content":"test + snowman ☃"}';
    final origin = await server((request) async {
      expect(request.uri.path, '/callback');
      expect(request.uri.queryParameters['token'], 'dummy');
      expect(request.uri.queryParameters['amount'], '21000');
      expect(request.uri.queryParameters['nostr'], description);
      request.response.write('{"pr":"fake-invoice"}');
      await request.response.close();
    });
    addTearDown(() => origin.close(force: true));
    final service = await routing();
    final connections = <String>[];
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async => [InternetAddress('8.8.8.8')],
      connect: (address, port) {
        connections.add('${address.address}:$port');
        return Socket.startConnect(InternetAddress.loopbackIPv4, origin.port);
      },
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final result = await lookup
        .startInvoiceCallback(
            callback:
                Uri.parse('https://zaptest.example.org/callback?token=dummy'),
            amountMsats: 21000,
            requestJson: description)
        .result
        .timeout(const Duration(seconds: 5));
    expect(result.body, '{"pr":"fake-invoice"}');
    expect(connections, ['8.8.8.8:443']);
  });

  test('invoice callback rejects private DNS, redirects and bad TLS', () async {
    var requests = 0;
    final origin = await server((request) async {
      requests++;
      request.response.statusCode = 302;
      request.response.headers.set('Location', 'https://127.0.0.1/leak');
      await request.response.close();
    });
    addTearDown(() => origin.close(force: true));
    final service = await routing();
    var connections = 0;
    ZapProviderHttpsLookup lookup(
            List<InternetAddress> addresses, SecurityContext? context) =>
        ZapProviderHttpsLookup.forTesting(
          routing: service,
          resolveHost: (_) async => addresses,
          connect: (_, __) {
            connections++;
            return Socket.startConnect(
                InternetAddress.loopbackIPv4, origin.port);
          },
          securityContext: context,
          environmentProxy: (_) => 'DIRECT',
        );
    final callback = Uri.parse('https://zaptest.example.org/callback');
    ZapProviderLookupOperation invoke(ZapProviderHttpsLookup value) =>
        value.startInvoiceCallback(
            callback: callback, amountMsats: 1, requestJson: '{}');
    await expectLater(
        invoke(lookup(
                [InternetAddress('8.8.8.8'), InternetAddress('127.0.0.1')],
                trustedContext()))
            .result,
        throwsA(anything));
    expect(connections, 0);
    await expectLater(
        invoke(lookup([InternetAddress('8.8.8.8')],
                SecurityContext(withTrustedRoots: false)))
            .result,
        throwsA(anything));
    expect(requests, 0);
    final result =
        await invoke(lookup([InternetAddress('8.8.8.8')], trustedContext()))
            .result;
    expect(result.statusCode, 302);
    expect(requests, 1);
  });

  test('unsafe callback is rejected before DNS or socket creation', () async {
    final service = await routing();
    var dns = 0;
    var connections = 0;
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async {
        dns++;
        return [InternetAddress('8.8.8.8')];
      },
      connect: (address, port) {
        connections++;
        return Socket.startConnect(address, port);
      },
      securityContext: null,
      environmentProxy: (_) => 'DIRECT',
    );
    expect(
      () => lookup.startInvoiceCallback(
          callback: Uri.parse('http://127.0.0.1:8080/secret'),
          amountMsats: 21000,
          requestJson: '{}'),
      throwsFormatException,
    );
    expect(dns, 0);
    expect(connections, 0);
  });

  test('invoice callback rejects oversized and compressed response bodies',
      () async {
    final origin = await server((request) async {
      if (request.uri.path == '/large') {
        request.response.write('x' * 16385);
      } else {
        request.response.headers.set('Content-Encoding', 'gzip');
        request.response.add([0, 1, 2]);
      }
      await request.response.close();
    });
    addTearDown(() => origin.close(force: true));
    final service = await routing();
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async => [InternetAddress('8.8.8.8')],
      connect: (_, __) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, origin.port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    for (final path in ['large', 'compressed']) {
      await expectLater(
        lookup
            .startInvoiceCallback(
                callback: Uri.parse('https://zaptest.example.org/$path'),
                amountMsats: 1,
                requestJson: '{}')
            .result,
        throwsA(anything),
      );
    }
  });

  test('invoice callback does not fall back when Tor resolution fails',
      () async {
    final proxy = await FakeTor.start(0, rejectResolve: true);
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    var localDns = 0;
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async {
        localDns++;
        throw StateError('local target DNS');
      },
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: null,
      environmentProxy: (_) => 'DIRECT',
    );
    await expectLater(
      lookup
          .startInvoiceCallback(
              callback: Uri.parse('https://zaptest.example.org/callback'),
              amountMsats: 1,
              requestJson: '{}')
          .result
          .timeout(const Duration(seconds: 5)),
      throwsA(anything),
    );
    expect(localDns, 0);
    expect(proxy.connectedAddresses, isEmpty);
  });

  test('invoice callback uses fake Tor resolution and no local target DNS',
      () async {
    final origin = await server((request) async {
      expect(request.uri.path, '/callback');
      expect(request.uri.queryParameters['nostr'], '{"test":true}');
      request.response.write('{"pr":"fake"}');
      await request.response.close();
    });
    final proxy = await FakeTor.start(origin.port);
    addTearDown(() => origin.close(force: true));
    addTearDown(proxy.close);
    final service = await routing();
    await service.save(enabled: true, host: '127.0.0.1', port: proxy.port);
    var localDns = 0;
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async {
        localDns++;
        throw StateError('local target DNS');
      },
      connect: (address, port) => Socket.startConnect(address, port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final result = await lookup
        .startInvoiceCallback(
            callback: Uri.parse('https://zaptest.example.org/callback'),
            amountMsats: 1,
            requestJson: '{"test":true}')
        .result
        .timeout(const Duration(seconds: 5));
    expect(result.body, '{"pr":"fake"}');
    expect(localDns, 0);
    expect(proxy.resolvedHosts, ['zaptest.example.org']);
    expect(proxy.connectedAddresses, ['8.8.8.8:443']);
  });

  test('invoice callback is cancelled when routing changes', () async {
    final received = Completer<void>();
    final release = Completer<void>();
    final origin = await server((request) async {
      received.complete();
      await release.future;
      try {
        await request.response.close();
      } catch (_) {}
    });
    addTearDown(() {
      if (!release.isCompleted) release.complete();
      return origin.close(force: true);
    });
    final service = await routing();
    final lookup = ZapProviderHttpsLookup.forTesting(
      routing: service,
      resolveHost: (_) async => [InternetAddress('8.8.8.8')],
      connect: (_, __) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, origin.port),
      securityContext: trustedContext(),
      environmentProxy: (_) => 'DIRECT',
    );
    final op = lookup.startInvoiceCallback(
        callback: Uri.parse('https://zaptest.example.org/callback'),
        amountMsats: 1,
        requestJson: '{}');
    final failure = expectLater(op.result, throwsA(anything));
    await received.future.timeout(const Duration(seconds: 3));
    await service.save(enabled: true, host: '127.0.0.1', port: 9050);
    await failure.timeout(const Duration(seconds: 3));
  });
}

class FakeTor {
  FakeTor(this.server, this.originPort, this.privateResolution,
      this.rejectResolve, this.stallConnect);
  final ServerSocket server;
  final int originPort;
  final bool privateResolution;
  final bool rejectResolve;
  final bool stallConnect;
  final connectSeen = Completer<void>();
  final resolvedHosts = <String>[];
  final connectedAddresses = <String>[];
  final sockets = <Socket>[];
  int get port => server.port;

  static Future<FakeTor> start(int originPort,
      {bool privateResolution = false,
      bool rejectResolve = false,
      bool stallConnect = false}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = FakeTor(
        server, originPort, privateResolution, rejectResolve, stallConnect);
    server.listen(proxy.handle);
    return proxy;
  }

  void handle(Socket socket) {
    sockets.add(socket);
    var stage = 0;
    var buffer = <int>[];
    Socket? upstream;
    socket.listen((data) async {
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
        resolvedHosts.add(ascii.decode(buffer.sublist(5, 5 + length)));
        socket.add(rejectResolve
            ? [5, 4, 0, 1, 0, 0, 0, 0, 0, 0]
            : [
                5,
                0,
                0,
                1,
                ...(privateResolution ? [127, 0, 0, 1] : [8, 8, 8, 8]),
                0,
                0
              ]);
        stage = 3;
        await socket.flush();
        await socket.close();
      } else if (command == 1 && type == 1 && buffer.length >= 10) {
        final address = buffer.sublist(4, 8).join('.');
        final port = buffer[8] * 256 + buffer[9];
        connectedAddresses.add('$address:$port');
        if (!connectSeen.isCompleted) connectSeen.complete();
        if (stallConnect) {
          stage = 3;
          return;
        }
        final remainder = buffer.sublist(10);
        buffer = [];
        upstream =
            await Socket.connect(InternetAddress.loopbackIPv4, originPort);
        sockets.add(upstream!);
        upstream!.listen(socket.add,
            onDone: socket.destroy, onError: (_) => socket.destroy());
        socket.add([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
        stage = 2;
        if (remainder.isNotEmpty) upstream!.add(remainder);
      }
    }, onDone: () => upstream?.destroy(), onError: (_) => upstream?.destroy());
  }

  Future<void> close() async {
    for (final socket in sockets) {
      socket.destroy();
    }
    await server.close();
  }
}
