import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/blossom.dart';
import 'package:molstr/core/nostr/encrypted_attachment.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/http_url_policy.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/ui/render/private_attachment_card.dart';

class _Identity extends IdentityService {
  int signs = 0;
  @override
  Future<NostrEvent> signEvent(
      {required int kind,
      required String content,
      List<List<String>> tags = const [],
      int? createdAt}) async {
    signs++;
    return NostrEvent.sign(
        privateKeyHex: '1a' * 32,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: createdAt ?? 1700000000);
  }
}

class _RealHttp extends HttpOverrides {}

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('No automatic attachment networking');
  }
}

class _FailOpeningClient implements HttpClient {
  bool closed = false;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    throw const SocketException('secret must not reach UI');
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('opening failures report only the reached checkpoint and close client',
      () async {
    final phases = <BoundedHttpPhase>[];
    final client = _FailOpeningClient();
    await expectLater(
        BlossomUpload.upload(
            bytes: [1, 2, 3],
            filename: 'encrypted.bin',
            mimeType: 'application/octet-stream',
            server: 'https://example.com',
            identityService: _Identity(),
            onTransportPhase: phases.add,
            clientFactory: () => client),
        throwsA(isA<SocketException>()));
    expect(phases, [BoundedHttpPhase.openingRequest]);
    expect(client.closed, isTrue);
  });
  test(
      'attachment upload transports ciphertext only and auth excludes decryption secrets',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final clear = utf8.encode(
        'Private attachment content that must not be uploaded as plaintext.');
    final prepared = await PreparedAttachment.encrypt(clear, 'image/png');
    List<int>? received;
    String? auth;
    String? contentType;
    String? bodyHash;
    server.listen((request) async {
      received = await request
          .fold<List<int>>([], (bytes, chunk) => bytes..addAll(chunk));
      auth = request.headers.value('authorization');
      contentType = request.headers.value('content-type');
      bodyHash = request.headers.value('x-sha-256');
      request.response.headers.contentType = ContentType.json;
      request.response
          .write(jsonEncode({'url': 'https://example.com/encrypted.bin'}));
      await request.response.close();
    });
    final identity = _Identity();
    final stages = <BlossomUploadStage>[];
    final phases = <BoundedHttpPhase>[];
    final url = await BlossomUpload.upload(
        bytes: prepared.encrypted,
        filename: 'encrypted.bin',
        mimeType: 'application/octet-stream',
        server: 'http://127.0.0.1:${server.port}',
        identityService: identity,
        onStage: stages.add,
        onTransportPhase: phases.add,
        clientFactory: () => _RealHttp().createHttpClient(null));
    expect(stages, BlossomUploadStage.values);
    expect(phases, BoundedHttpPhase.values);
    expect(received, prepared.encrypted);
    expect(received, isNot(clear));
    expect(contentType, 'application/octet-stream');
    expect(bodyHash, sha256.convert(prepared.encrypted).toString());
    final authJson =
        utf8.decode(base64Decode(auth!.substring('Nostr '.length)));
    expect(authJson, isNot(contains(prepared.keyHex)));
    expect(authJson, isNot(contains(prepared.nonceHex)));
    expect(await prepared.atUrl(url).decrypt(received!), clear);
  });

  test(
      'host rejection exposes only stage and status, never response text or secrets',
      () async {
    var status = 415;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await request.drain<void>();
      request.response.statusCode = status;
      request.response.write(
          'private-key=secret; bearer-token=do-not-display; https://bad.invalid');
      await request.response.close();
    });
    for (final code in [401, 402, 403, 409, 411, 413, 415, 429, 500]) {
      status = code;
      final stages = <BlossomUploadStage>[];
      try {
        await BlossomUpload.upload(
            bytes: [1, 2],
            filename: 'encrypted.bin',
            mimeType: 'application/octet-stream',
            server: 'http://127.0.0.1:${server.port}',
            identityService: _Identity(),
            onStage: stages.add,
            clientFactory: () => _RealHttp().createHttpClient(null));
        fail('Rejected upload must not succeed');
      } on BlossomUploadRejected catch (error) {
        expect(error.statusCode, code);
        expect(error.safeMessage, contains('HTTP $code'));
        expect(error.toString(), isNot(contains('secret')));
        expect(error.toString(), isNot(contains('bad.invalid')));
        expect(stages,
            [BlossomUploadStage.authorization, BlossomUploadStage.transfer]);
      }
    }
  });

  test('wrong-account upload authorization never reaches the network',
      () async {
    var requests = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      requests++;
      request.response.close();
    });
    await expectLater(
        BlossomUpload.upload(
            bytes: [1, 2, 3],
            filename: 'encrypted.bin',
            mimeType: 'application/octet-stream',
            server: 'http://127.0.0.1:${server.port}',
            identityService: _Identity(),
            expectedPubkey: '00' * 32),
        throwsStateError);
    expect(requests, 0);
  });

  testWidgets(
      'displaying encrypted media does not fetch, decrypt or create image widgets',
      (tester) async {
    final overrides = _NoNetwork();
    final previous = HttpOverrides.current;
    HttpOverrides.global = overrides;
    addTearDown(() => HttpOverrides.global = previous);
    final prepared = await PreparedAttachment.encrypt([1, 2], 'image/png');
    final descriptor = prepared.atUrl('https://example.com/encrypted.bin');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PrivateAttachmentCard(
                attachment: descriptor, isAccountCurrent: () async => true))));
    await tester.pumpAndSettle();
    expect(find.text('Encrypted image attachment'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining(descriptor.keyHex), findsNothing);
    expect(find.textContaining(descriptor.url), findsNothing);
    expect(overrides.calls, 0);
  });
}
