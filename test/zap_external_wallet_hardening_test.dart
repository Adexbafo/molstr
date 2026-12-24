import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/lnurl.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_service.dart';
import 'package:molstr/ui/payments/zap_sheet.dart';
import 'package:molstr/ui/widgets/molstr_qr_box.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _fixtureDir = 'test/fixtures/zap_validation';
const _discoveryCert = 'test/fixtures/zap_tls/test-cert.pem';
const _discoveryKey = 'test/fixtures/zap_tls/test-only-key.pem';
const _callbackCert = 'test/fixtures/zap_tls/test-callback-cert.pem';
const _callbackKey = 'test/fixtures/zap_tls/test-callback-only-key.pem';
const _senderPubkey =
    '2c0b7cf95324a07d05398b240174dc0c2be444d96b159aa6c7f7b1e668680991';
const _recipientPubkey =
    '4f355bdcb7cc0af728ef3cceb9615d90684bb5b2ca5f859ab0f0b704075871aa';

String _readFixture(String name) =>
    File('$_fixtureDir/$name').readAsStringSync();

NostrEvent _fixtureEvent(String name) => NostrEvent.fromJsonVerified(
      jsonDecode(_readFixture(name)) as Map<String, dynamic>,
    )!;

class _ControllableOp implements ZapProviderLookupOperation {
  _ControllableOp(this._completer);

  final Completer<ZapProviderLookupResponse> _completer;
  bool cancelled = false;

  @override
  Future<ZapProviderLookupResponse> get result => _completer.future;

  @override
  void cancel() {
    if (cancelled) return;
    cancelled = true;
    if (!_completer.isCompleted) {
      _completer.completeError(const SocketException('cancelled'));
    }
  }
}

class _StubLookup implements ZapProviderLookup, ZapInvoiceCallbackLookup {
  _StubLookup({this.onDiscovery, this.onCallback});

  final ZapProviderLookupOperation Function(Uri url)? onDiscovery;
  final ZapProviderLookupOperation Function({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  })? onCallback;

  int discoveryCalls = 0;
  int callbackCalls = 0;

  @override
  ZapProviderLookupOperation start(Uri url) {
    discoveryCalls++;
    return onDiscovery!(url);
  }

  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) {
    callbackCalls++;
    return onCallback!(
      callback: callback,
      amountMsats: amountMsats,
      requestJson: requestJson,
    );
  }
}

ZapProviderLookupOperation _immediateResponse(
  int statusCode,
  Map<String, dynamic> body,
) {
  final c = Completer<ZapProviderLookupResponse>()
    ..complete(
      ZapProviderLookupResponse(statusCode: statusCode, body: jsonEncode(body)),
    );
  return _ControllableOp(c);
}

class _FixtureIdentityService extends IdentityService {
  _FixtureIdentityService({
    required this.activePubkey,
    required this.onSign,
  });

  String? activePubkey;
  int credentialGeneration = 0;
  bool mutatingCredentials = false;
  Future<void> Function()? beforeRead;
  @override
  int get mutationGeneration => credentialGeneration;
  @override
  bool get isMutatingCredentials => mutatingCredentials;
  final Future<NostrEvent> Function({
    required int kind,
    required String content,
    required List<List<String>> tags,
  }) onSign;

  @override
  Future<Identity?> currentIdentity() async {
    if (beforeRead != null) await beforeRead!();
    final pk = activePubkey;
    if (pk == null) return null;
    return Identity(pubkey: pk, npub: Nip19.npubFromHex(pk));
  }

  @override
  Future<NostrEvent> signEvent({
    required int kind,
    required String content,
    List<List<String>> tags = const [],
    int? createdAt,
  }) =>
      onSign(kind: kind, content: content, tags: tags);
}

class _HandoffHarness {
  _HandoffHarness(this.identity, this.lookup);
  final _FixtureIdentityService identity;
  final _StubLookup lookup;
  final launches = <Uri>[];
  final relays = <String>['wss://relay.example.com'];
  int signs = 0;
  int generation = 0;
  bool routeReady = true;
  bool routeThrows = false;
  DateTime clock =
      DateTime.fromMillisecondsSinceEpoch(1700000100000, isUtc: true);
}

Future<_HandoffHarness> _mountHandoff(
  WidgetTester tester, {
  Future<bool> Function(Uri)? launch,
  ValueNotifier<String>? name,
  bool proxied = false,
  Future<void> Function()? signingInterruption,
  void Function(_HandoffHarness)? configure,
  void Function(_HandoffHarness)? discoveryResult,
  void Function(_HandoffHarness)? signingResult,
  void Function(_HandoffHarness)? callbackResult,
  Size size = const Size(1200, 1800),
  double textScale = 1,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.reset();
  });
  late final _HandoffHarness harness;
  final identity = _FixtureIdentityService(
      activePubkey: _senderPubkey,
      onSign: ({required kind, required content, required tags}) async {
        harness.signs++;
        await signingInterruption?.call();
        signingResult?.call(harness);
        return _fixtureEvent('request.json');
      });
  final lookup = _StubLookup(
    onDiscovery: (_) {
      discoveryResult?.call(harness);
      return _immediateResponse(200, {
        'callback': 'https://callback.example.net/lnurlp/alice/pay',
        'minSendable': 1000,
        'maxSendable': 1000000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': 'ab' * 32,
      });
    },
    onCallback: (
        {required callback, required amountMsats, required requestJson}) {
      callbackResult?.call(harness);
      return _immediateResponse(200, {
        'pr': _readFixture(proxied ? 'wrong-description.txt' : 'invoice.txt')
            .trim()
      });
    },
  );
  harness = _HandoffHarness(identity, lookup);
  configure?.call(harness);
  final relay = RelayService();
  Widget sheet(String recipient) => ZapSheet(
        recipientName: recipient,
        recipientLud16: 'alice@zaptest.example.org',
        recipientPubkeyHex: _recipientPubkey,
        noteEvent: _fixtureEvent('target.json'),
        relays: harness.relays,
        identityService: identity,
        relayService: relay,
        discoveryLookupOverride: lookup,
        callbackLookupOverride: lookup,
        routingGenerationOverride: () => harness.generation,
        isRouteReadyOverride: () {
          if (harness.routeThrows) throw StateError('Route status unavailable');
          return harness.routeReady;
        },
        clockOverride: () => harness.clock,
        openWallet: (uri) async {
          harness.launches.add(uri);
          return launch == null ? true : await launch(uri);
        },
      );
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
    builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!),
    home: Scaffold(
        body: name == null
            ? sheet('Alice')
            : ValueListenableBuilder<String>(
                valueListenable: name,
                builder: (_, value, child) => sheet(value))),
  ));
  await tester.tap(find.text('21'));
  await tester.pump();
  await tester.ensureVisible(find.text('Get Lightning invoice'));
  await tester.tap(find.text('Get Lightning invoice'));
  await tester.pumpAndSettle();
  return harness;
}

Finder get _handoffButton => find.widgetWithText(FilledButton, 'Open wallet');
Future<void> _reviewHandoff(WidgetTester tester) async {
  await tester.ensureVisible(_handoffButton);
  await tester.tap(_handoffButton);
  await tester.pumpAndSettle();
}

Future<void> _allowHandoff(WidgetTester tester) async {
  await _reviewHandoff(tester);
  await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: _handoffButton));
  await tester.pumpAndSettle();
}

void main() {
  final wallNow = DateTime.fromMillisecondsSinceEpoch(
    1700000100 * 1000,
    isUtc: true,
  );
  final targetNote = _fixtureEvent('target.json');
  final fixtureRequest = _fixtureEvent('request.json');
  final validInvoice = _readFixture('invoice.txt').trim();
  final testnetInvoice = _readFixture('testnet.txt').trim();
  final wrongDescInvoice = _readFixture('wrong-description.txt').trim();

  test(
    'production ZapProviderHttpsLookup refuses uninstalled TorProxyService',
    () async {
      SharedPreferences.setMockInitialValues({});
      final uninstalled = TorProxyService(
        preferences: await SharedPreferences.getInstance(),
      );
      expect(uninstalled.isInstalled, isFalse);
      final lookup = ZapProviderHttpsLookup(routing: uninstalled);
      final op = lookup.start(
        Uri.parse('https://rizful.com/.well-known/lnurlp/alice'),
      );
      await expectLater(op.result, throwsA(isA<SocketException>()));
    },
  );

  test(
    'pinned TLS cross-host external-wallet discovery + callback succeed and reject redirects, private DNS, status:ERROR, mixed-case, and testnet invoices',
    () async {
      var redirectDiscovery = false;
      var errorStatusWithPr = false;
      String invoiceToReturn = validInvoice;

      final discoveryServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain(_discoveryCert)
          ..usePrivateKey(_discoveryKey),
      );
      discoveryServer.listen((req) async {
        if (redirectDiscovery) {
          req.response.statusCode = 302;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            'http://127.0.0.1:9999/steal',
          );
          await req.response.close();
          return;
        }
        expect(req.uri.path, '/.well-known/lnurlp/alice');
        req.response.write(
          jsonEncode({
            'callback': 'https://callback.example.net/lnurlp/alice/pay?ref=1',
            'minSendable': 1000,
            'maxSendable': 1000000,
            'metadata': '[]',
            'allowsNostr': true,
            'nostrPubkey': 'ab' * 32,
          }),
        );
        await req.response.close();
      });
      addTearDown(() => discoveryServer.close(force: true));

      final callbackServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain(_callbackCert)
          ..usePrivateKey(_callbackKey),
      );
      callbackServer.listen((req) async {
        expect(req.uri.path, '/lnurlp/alice/pay');
        expect(req.uri.queryParameters['ref'], '1');
        expect(req.uri.queryParameters['amount'], '21000');
        expect(
          req.uri.queryParameters['nostr'],
          jsonEncode(fixtureRequest.toJson()),
        );
        req.response.write(
          jsonEncode({
            if (errorStatusWithPr) 'status': 'ERROR',
            'pr': invoiceToReturn,
          }),
        );
        await req.response.close();
      });
      addTearDown(() => callbackServer.close(force: true));

      SharedPreferences.setMockInitialValues({});
      final torService = TorProxyService(
        preferences: await SharedPreferences.getInstance(),
      );
      final trusted = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(_discoveryCert)
        ..setTrustedCertificates(_callbackCert);

      var returnPrivateIp = false;
      var connectAttempts = 0;
      final transport = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (host) async {
          if (returnPrivateIp) return [InternetAddress('10.0.0.8')];
          return [
            InternetAddress(
              host == 'zaptest.example.org' ? '8.8.8.8' : '9.9.9.9',
            ),
          ];
        },
        connect: (address, _) {
          connectAttempts++;
          return Socket.startConnect(
            InternetAddress.loopbackIPv4,
            address.address == '8.8.8.8'
                ? discoveryServer.port
                : callbackServer.port,
          );
        },
        securityContext: trusted,
        environmentProxy: (_) => 'DIRECT',
      );

      final address = LightningAddress.parse('alice@zaptest.example.org');
      final params = await fetchLnurlPayParams(address, lookup: transport);
      expect(params.allowsNostr, isTrue);
      expect(params.nostrPubkey, 'ab' * 32);

      final verified = await fetchZapInvoice(
        params: params,
        zapRequest: fixtureRequest,
        amountMsats: 21000,
        callbackLookup: transport,
        expectedSenderPubkey: _senderPubkey,
        expectedRecipientPubkey: _recipientPubkey,
        expectedEventId: targetNote.id,
        enforceExpectedEventBinding: true,
        clock: () => wallNow,
      );
      expect(verified, validInvoice);

      // 302 redirect on discovery fails closed.
      redirectDiscovery = true;
      await expectLater(
        fetchLnurlPayParams(address, lookup: transport),
        throwsFormatException,
      );
      redirectDiscovery = false;

      // Private DNS answer fails closed without opening a TCP socket, and
      // error text does not leak private IP or URL.
      returnPrivateIp = true;
      final beforePrivateConnects = connectAttempts;
      try {
        await fetchLnurlPayParams(address, lookup: transport);
        fail('Expected private IP lookup to fail');
      } on FormatException catch (e) {
        expect(e.message, isNot(contains('10.0.0.8')));
        expect(e.message, isNot(contains('zaptest.example.org')));
      }
      expect(connectAttempts, beforePrivateConnects);
      returnPrivateIp = false;

      // {"status": "ERROR", "pr": validInvoice} fails closed.
      errorStatusWithPr = true;
      await expectLater(
        fetchZapInvoice(
          params: params,
          zapRequest: fixtureRequest,
          amountMsats: 21000,
          callbackLookup: transport,
          clock: () => wallNow,
        ),
        throwsFormatException,
      );
      errorStatusWithPr = false;

      // Mixed-case Bech32, testnet invoice, wrong description, and expired clock fail closed.
      for (final badPr in [
        'L${validInvoice.substring(1)}',
        testnetInvoice,
        wrongDescInvoice,
        '${validInvoice.substring(0, validInvoice.length - 1)}'
            '${validInvoice.endsWith('q') ? 'p' : 'q'}',
      ]) {
        invoiceToReturn = badPr;
        await expectLater(
          fetchZapInvoice(
            params: params,
            zapRequest: fixtureRequest,
            amountMsats: 21000,
            callbackLookup: transport,
            clock: () => wallNow,
          ),
          throwsFormatException,
        );
      }
      invoiceToReturn = validInvoice;
      await expectLater(
        fetchZapInvoice(
          params: params,
          zapRequest: fixtureRequest,
          amountMsats: 21000,
          callbackLookup: transport,
          clock: () => wallNow.add(const Duration(hours: 2)),
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'timeout and ZapExternalRequestControl.cancel abort active transport operations immediately',
    () async {
      final stalledDiscovery = _ControllableOp(Completer());
      final stalledCallback = _ControllableOp(Completer());
      final stub = _StubLookup(
        onDiscovery: (_) => stalledDiscovery,
        onCallback: ({
          required callback,
          required amountMsats,
          required requestJson,
        }) =>
            stalledCallback,
      );

      await expectLater(
        fetchLnurlPayParams(
          LightningAddress.parse('alice@zaptest.example.org'),
          lookup: stub,
          timeout: const Duration(milliseconds: 30),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('timed out'),
          ),
        ),
      );
      expect(stalledDiscovery.cancelled, isTrue);

      final control = ZapExternalRequestControl();
      final pending = fetchZapInvoice(
        params: LnurlPayParams(
          callback: 'https://callback.example.net/lnurlp/alice/pay',
          minSendable: 1000,
          maxSendable: 100000,
          metadata: '[]',
          allowsNostr: true,
          nostrPubkey: 'ab' * 32,
        ),
        zapRequest: fixtureRequest,
        amountMsats: 21000,
        callbackLookup: stub,
        clock: () => wallNow,
        control: control,
      );
      final expectation = expectLater(pending, throwsFormatException);
      control.cancel();
      await expectation;
      expect(stalledCallback.cancelled, isTrue);
    },
  );

  test(
    'acquireExternalWalletZapInvoice aborts before callback on route change or identity switch during signing, and rejects mismatched target notes',
    () async {
      var generation = 1;
      var routeReady = true;
      var activeSender = _senderPubkey;

      _StubSetup makeStub({void Function()? duringSign}) {
        final stub = _StubLookup(
          onDiscovery: (_) => _immediateResponse(200, {
            'callback': 'https://callback.example.net/lnurlp/alice/pay',
            'minSendable': 1000,
            'maxSendable': 100000,
            'metadata': '[]',
            'allowsNostr': true,
            'nostrPubkey': 'ab' * 32,
          }),
          onCallback: ({
            required callback,
            required amountMsats,
            required requestJson,
          }) =>
              _immediateResponse(200, {'status': 'OK', 'pr': validInvoice}),
        );
        return _StubSetup(stub, duringSign);
      }

      Future<String> runAcquire(
        _StubSetup setup, {
        NostrEvent? noteOverride,
        String recipientOverride = _recipientPubkey,
      }) =>
          acquireExternalWalletZapInvoice(
            sats: 21,
            comment: 'Test zap',
            recipientLud16: 'alice@zaptest.example.org',
            recipientPubkeyHex: recipientOverride,
            noteEvent: noteOverride,
            relays: const ['wss://relay.example.com'],
            readActiveSenderPubkey: () async => activeSender,
            signZapRequest: ({required content, required tags}) async {
              setup.duringSign?.call();
              return fixtureRequest;
            },
            discoveryLookupOverride: setup.stub,
            callbackLookupOverride: setup.stub,
            routingGenerationOverride: () => generation,
            isRouteReadyOverride: () => routeReady,
            clock: () => wallNow,
          );

      // Happy path with verified note target.
      final okSetup = makeStub();
      expect(await runAcquire(okSetup, noteOverride: targetNote), validInvoice);
      expect(okSetup.stub.discoveryCalls, 1);
      expect(okSetup.stub.callbackCalls, 1);

      // Route generation change while Amber/Bunker is signing -> zero callback calls!
      final routeChangeSetup = makeStub(duringSign: () => generation++);
      await expectLater(
        runAcquire(routeChangeSetup, noteOverride: targetNote),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('routing changed'),
          ),
        ),
      );
      expect(routeChangeSetup.stub.discoveryCalls, 1);
      expect(routeChangeSetup.stub.callbackCalls, 0);

      // Active identity switch while signing -> zero callback calls!
      final signerSwitchSetup =
          makeStub(duringSign: () => activeSender = 'ee' * 32);
      await expectLater(
        runAcquire(signerSwitchSetup, noteOverride: targetNote),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('identity changed'),
          ),
        ),
      );
      expect(signerSwitchSetup.stub.callbackCalls, 0);
      activeSender = _senderPubkey;

      // Target note author mismatch -> zero discovery or callback calls!
      final noteMismatchSetup = makeStub();
      await expectLater(
        runAcquire(
          noteMismatchSetup,
          noteOverride: targetNote,
          recipientOverride: '99' * 32,
        ),
        throwsFormatException,
      );
      expect(noteMismatchSetup.stub.discoveryCalls, 0);
      expect(noteMismatchSetup.stub.callbackCalls, 0);

      // Missing/uninstalled route -> fails closed before discovery!
      routeReady = false;
      final unreadySetup = makeStub();
      await expectLater(
        runAcquire(unreadySetup, noteOverride: targetNote),
        throwsFormatException,
      );
      expect(unreadySetup.stub.discoveryCalls, 0);
      routeReady = true;

      // Profile zap (noteEvent: null) rejects a signed request carrying an unexpected `e` tag.
      final unexpectedETagSetup = makeStub();
      await expectLater(
        runAcquire(unexpectedETagSetup, noteOverride: null),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Unexpected event tag on profile zap'),
          ),
        ),
      );
      expect(unexpectedETagSetup.stub.discoveryCalls, 1);
      expect(unexpectedETagSetup.stub.callbackCalls, 0);
    },
  );

  test(
    'external-wallet discovery and cross-host callback route over Tor SOCKS5 RESOLVE + CONNECT without local DNS or direct fallback',
    () async {
      final discoveryServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain(_discoveryCert)
          ..usePrivateKey(_discoveryKey),
      );
      discoveryServer.listen((req) async {
        req.response.write(
          jsonEncode({
            'callback': 'https://callback.example.net/lnurlp/alice/pay',
            'minSendable': 1000,
            'maxSendable': 1000000,
            'metadata': '[]',
            'allowsNostr': true,
            'nostrPubkey': 'ab' * 32,
          }),
        );
        await req.response.close();
      });
      addTearDown(() => discoveryServer.close(force: true));

      final callbackServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain(_callbackCert)
          ..usePrivateKey(_callbackKey),
      );
      callbackServer.listen((req) async {
        req.response.write(jsonEncode({'status': 'OK', 'pr': validInvoice}));
        await req.response.close();
      });
      addTearDown(() => callbackServer.close(force: true));

      final torProxy = await _DualOriginFakeTor.start(
        discoveryPort: discoveryServer.port,
        callbackPort: callbackServer.port,
      );
      addTearDown(torProxy.close);

      SharedPreferences.setMockInitialValues({});
      final torService = TorProxyService(
        preferences: await SharedPreferences.getInstance(),
      );
      await torService.save(
        enabled: true,
        host: '127.0.0.1',
        port: torProxy.port,
      );

      var localTargetDns = 0;
      final trusted = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(_discoveryCert)
        ..setTrustedCertificates(_callbackCert);
      final transport = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (_) async {
          localTargetDns++;
          throw StateError(
              'Target hostname must never resolve locally in Tor mode');
        },
        connect: (address, port) => Socket.startConnect(address, port),
        securityContext: trusted,
        environmentProxy: (_) => 'DIRECT',
      );

      final resultInvoice = await acquireExternalWalletZapInvoice(
        sats: 21,
        comment: 'Test zap',
        recipientLud16: 'alice@zaptest.example.org',
        recipientPubkeyHex: _recipientPubkey,
        noteEvent: targetNote,
        relays: const ['wss://relay.example.com'],
        readActiveSenderPubkey: () async => _senderPubkey,
        signZapRequest: ({required content, required tags}) async =>
            fixtureRequest,
        discoveryLookupOverride: transport,
        callbackLookupOverride: transport,
        routingGenerationOverride: () => torService.routingGeneration,
        isRouteReadyOverride: () => true,
        clock: () => wallNow,
      );
      expect(resultInvoice, validInvoice);
      expect(localTargetDns, 0);
      expect(
        torProxy.resolvedHosts,
        ['zaptest.example.org', 'callback.example.net'],
      );
      expect(torProxy.connectedTargets, ['8.8.8.8:443', '9.9.9.9:443']);

      // When Tor SOCKS5 RESOLVE fails, fail closed with zero direct fallback.
      torProxy.rejectResolve = true;
      await expectLater(
        acquireExternalWalletZapInvoice(
          sats: 21,
          comment: 'Test zap',
          recipientLud16: 'alice@zaptest.example.org',
          recipientPubkeyHex: _recipientPubkey,
          noteEvent: targetNote,
          relays: const ['wss://relay.example.com'],
          readActiveSenderPubkey: () async => _senderPubkey,
          signZapRequest: ({required content, required tags}) async =>
              fixtureRequest,
          discoveryLookupOverride: transport,
          callbackLookupOverride: transport,
          routingGenerationOverride: () => torService.routingGeneration,
          isRouteReadyOverride: () => true,
          clock: () => wallNow,
        ),
        throwsFormatException,
      );
      expect(localTargetDns, 0);
    },
  );

  for (final invalidation in ['routing', 'identity', 'expiry', 'background']) {
    testWidgets('ZapSheet removes stale invoice QR after $invalidation change',
        (tester) async {
      var generation = 0;
      var clock = wallNow;
      final identity = _FixtureIdentityService(
        activePubkey: _senderPubkey,
        onSign: ({required kind, required content, required tags}) async =>
            fixtureRequest,
      );
      final stub = _StubLookup(
        onDiscovery: (_) => _immediateResponse(200, {
          'callback': 'https://callback.example.net/lnurlp/alice/pay',
          'minSendable': 1000,
          'maxSendable': 1000000,
          'metadata': '[]',
          'allowsNostr': true,
          'nostrPubkey': 'ab' * 32,
        }),
        onCallback: (
                {required callback,
                required amountMsats,
                required requestJson}) =>
            _immediateResponse(200, {'pr': validInvoice}),
      );
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ZapSheet(
        recipientName: 'Alice',
        recipientLud16: 'alice@zaptest.example.org',
        recipientPubkeyHex: _recipientPubkey,
        noteEvent: targetNote,
        relays: const ['wss://relay.example.com'],
        identityService: identity,
        relayService: RelayService(),
        discoveryLookupOverride: stub,
        callbackLookupOverride: stub,
        routingGenerationOverride: () => generation,
        isRouteReadyOverride: () => true,
        clockOverride: () => clock,
      ))));
      await tester.tap(find.text('21'));
      await tester.pump();
      await tester.tap(find.text('Get Lightning invoice'));
      await tester.pumpAndSettle();
      expect(find.byType(MolStrQrBox), findsOneWidget);
      if (invalidation == 'routing') generation++;
      if (invalidation == 'identity') identity.activePubkey = 'ab' * 32;
      if (invalidation == 'expiry') clock = clock.add(const Duration(days: 1));
      if (invalidation == 'background') {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        // Flutter does not schedule rendering while paused. Inspect the first
        // resumed frame, where a stale QR must no longer be present.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(MolStrQrBox), findsNothing);
      expect(find.textContaining('Invoice expired or payment context changed'),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'proxied description requires explicit acknowledgment before exposing any invoice',
      (tester) async {
    final identity = _FixtureIdentityService(
      activePubkey: _senderPubkey,
      onSign: ({required kind, required content, required tags}) async =>
          fixtureRequest,
    );
    final stub = _StubLookup(
      onDiscovery: (_) => _immediateResponse(200, {
        'callback': 'https://callback.example.net/lnurlp/alice/pay',
        'minSendable': 1000,
        'maxSendable': 1000000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': 'ab' * 32,
      }),
      onCallback: (
              {required callback,
              required amountMsats,
              required requestJson}) =>
          _immediateResponse(200, {'pr': wrongDescInvoice}),
    );
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ZapSheet(
      recipientName: 'Alice',
      recipientLud16: 'alice@zaptest.example.org',
      recipientPubkeyHex: _recipientPubkey,
      noteEvent: targetNote,
      relays: const ['wss://relay.example.com'],
      identityService: identity,
      relayService: RelayService(),
      discoveryLookupOverride: stub,
      callbackLookupOverride: stub,
      routingGenerationOverride: () => 0,
      isRouteReadyOverride: () => true,
      clockOverride: () => wallNow,
    ))));
    await tester.tap(find.text('21'));
    await tester.pump();
    await tester.tap(find.text('Get Lightning invoice'));
    await tester.pumpAndSettle();
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(find.text(wrongDescInvoice), findsNothing);
    final copy = tester
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'));
    expect(copy.onPressed, isNull);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(find.byType(MolStrQrBox), findsOneWidget);
    expect(find.text(wrongDescInvoice), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'ZapSheet renders verified external-wallet invoice, does not pay through NWC, supports Cancel, and cancels socket on dispose',
    (tester) async {
      final identity = _FixtureIdentityService(
        activePubkey: _senderPubkey,
        onSign: ({required kind, required content, required tags}) async =>
            fixtureRequest,
      );
      final stub = _StubLookup(
        onDiscovery: (_) => _immediateResponse(200, {
          'callback': 'https://callback.example.net/lnurlp/alice/pay',
          'minSendable': 1000,
          'maxSendable': 1000000,
          'metadata': '[]',
          'allowsNostr': true,
          'nostrPubkey': 'ab' * 32,
        }),
        onCallback: ({
          required callback,
          required amountMsats,
          required requestJson,
        }) =>
            _immediateResponse(200, {'status': 'OK', 'pr': validInvoice}),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ZapSheet(
              recipientName: 'Alice',
              recipientLud16: 'alice@zaptest.example.org',
              recipientPubkeyHex: _recipientPubkey,
              noteEvent: targetNote,
              relays: const ['wss://relay.example.com'],
              identityService: identity,
              relayService: RelayService(),
              discoveryLookupOverride: stub,
              callbackLookupOverride: stub,
              routingGenerationOverride: () => 0,
              isRouteReadyOverride: () => true,
              clockOverride: () => wallNow,
            ),
          ),
        ),
      );

      await tester.tap(find.text('21'));
      await tester.pump();
      await tester.tap(find.text('Get Lightning invoice'));
      await tester.pumpAndSettle();

      expect(find.text('Pay 21 sats in your wallet'), findsOneWidget);
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Open wallet'), findsOneWidget);
      expect(
        find.textContaining(
            'Connected-wallet payments use a separate explicit review flow'),
        findsOneWidget,
      );

      // Verify Cancel button and dispose() both cancel an in-flight operation.
      final heldOp = _ControllableOp(Completer());
      final heldStub = _StubLookup(
        onDiscovery: (_) => heldOp,
        onCallback: ({
          required callback,
          required amountMsats,
          required requestJson,
        }) =>
            heldOp,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ZapSheet(
              key: const ValueKey('held-sheet'),
              recipientName: 'Alice',
              recipientLud16: 'alice@zaptest.example.org',
              recipientPubkeyHex: _recipientPubkey,
              noteEvent: targetNote,
              relays: const ['wss://relay.example.com'],
              identityService: identity,
              relayService: RelayService(),
              discoveryLookupOverride: heldStub,
              callbackLookupOverride: heldStub,
              routingGenerationOverride: () => 0,
              isRouteReadyOverride: () => true,
              clockOverride: () => wallNow,
            ),
          ),
        ),
      );

      await tester.tap(find.text('21'));
      await tester.pump();
      await tester.tap(find.text('Get Lightning invoice'));
      await tester.pump();
      expect(find.text('Cancel'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(heldOp.cancelled, isTrue);
      expect(find.text('Get Lightning invoice'), findsOneWidget);

      // Start again and unmount widget -> dispose() cancels in-flight socket.
      final heldOnDispose = _ControllableOp(Completer());
      final disposeStub = _StubLookup(
        onDiscovery: (_) => heldOnDispose,
        onCallback: ({
          required callback,
          required amountMsats,
          required requestJson,
        }) =>
            heldOnDispose,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ZapSheet(
              key: const ValueKey('dispose-sheet'),
              recipientName: 'Alice',
              recipientLud16: 'alice@zaptest.example.org',
              recipientPubkeyHex: _recipientPubkey,
              noteEvent: targetNote,
              relays: const ['wss://relay.example.com'],
              identityService: identity,
              relayService: RelayService(),
              discoveryLookupOverride: disposeStub,
              callbackLookupOverride: disposeStub,
              routingGenerationOverride: () => 0,
              isRouteReadyOverride: () => true,
              clockOverride: () => wallNow,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Get Lightning invoice'));
      await tester.pump();
      expect(heldOnDispose.cancelled, isFalse);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(heldOnDispose.cancelled, isTrue);

      // ZapSheet without TorProxyService (and without test overrides) fails closed.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ZapSheet(
              key: const ValueKey('missing-route-sheet'),
              recipientName: 'Alice',
              recipientLud16: 'alice@zaptest.example.org',
              recipientPubkeyHex: _recipientPubkey,
              noteEvent: targetNote,
              relays: const ['wss://relay.example.com'],
              identityService: identity,
              relayService: RelayService(),
              torProxyService: null,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Get Lightning invoice'));
      await tester.pumpAndSettle();
      expect(
        find.text('Secure network routing is unavailable.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
      'external Lightning launch requires review; cancellation is inert',
      (tester) async {
    final h = await _mountHandoff(tester);
    await _reviewHandoff(tester);
    expect(h.launches, isEmpty);
    expect(find.text('Open external Lightning wallet?'), findsOneWidget);
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text(validInvoice)),
        findsOneWidget);
    expect(find.text('Amount: 21 sats'), findsOneWidget);
    expect(find.text('Recipient: Alice'), findsOneWidget);
    expect(find.text('alice@zaptest.example.org'), findsOneWidget);
    expect(
        find.text('Recipient public key: $_recipientPubkey'), findsOneWidget);
    expect(find.text('Note: ${targetNote.id}'), findsOneWidget);
    expect(find.textContaining('outside MolStr’s Tor routing'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(h.launches, isEmpty);
    expect(find.byType(MolStrQrBox), findsOneWidget);
    expect(h.lookup.callbackCalls, 1);
  });
  for (final action in ['launch', 'copy']) {
    testWidgets('displayed invoice rejects in-place relay edits before $action',
        (tester) async {
      final writes = <Object?>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') writes.add(call.arguments);
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final h = await _mountHandoff(tester);
      final staleAction = action == 'launch'
          ? tester.widget<FilledButton>(_handoffButton).onPressed!
          : tester
              .widget<OutlinedButton>(
                  find.widgetWithText(OutlinedButton, 'Copy'))
              .onPressed!;
      h.relays.add('wss://changed.example.com');
      staleAction();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(h.launches, isEmpty);
      expect(writes, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(MolStrQrBox), findsNothing);
      expect(find.textContaining('Invoice expired or payment context changed'),
          findsOneWidget);
      expect(h.lookup.callbackCalls, 1);
    });
  }

  for (final change in ['relays', 'mutating', 'route', 'throwing-route']) {
    testWidgets(
        'observed external scope failure stays retired after $change restoration',
        (tester) async {
      final writes = <Object?>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') writes.add(call.arguments);
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final h = await _mountHandoff(tester);
      final queuedCopy = tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'))
          .onPressed!;
      final queuedLaunch =
          tester.widget<FilledButton>(_handoffButton).onPressed!;
      switch (change) {
        case 'relays':
          h.relays.add('wss://changed.example');
        case 'mutating':
          h.identity.mutatingCredentials = true;
        case 'route':
          h.routeReady = false;
        case 'throwing-route':
          h.routeThrows = true;
      }
      queuedCopy(); // Observe the failed scope, before the periodic tick.
      await tester.pump();
      switch (change) {
        case 'relays':
          h.relays.removeLast();
        case 'mutating':
          h.identity.mutatingCredentials = false;
        case 'route':
          h.routeReady = true;
        case 'throwing-route':
          h.routeThrows = false;
      }
      queuedCopy();
      queuedLaunch();
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      expect(h.launches, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(MolStrQrBox), findsNothing);
      expect(h.lookup.callbackCalls, 1);
      expect(tester.takeException(), isNull);
    });
  }

  for (final outcome in ['opened', 'false', 'unknown']) {
    testWidgets('Lightning $outcome launch consumes the whole sheet',
        (tester) async {
      final h = await _mountHandoff(tester, launch: (_) async {
        if (outcome == 'unknown') throw StateError('unknown launch');
        return outcome == 'opened';
      });
      final staleLaunch =
          tester.widget<FilledButton>(_handoffButton).onPressed!;
      final staleCopy = tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'))
          .onPressed!;
      await _allowHandoff(tester);
      expect(h.launches, hasLength(1));
      expect(h.launches.single.scheme, 'lightning');
      expect(h.launches.single.path, validInvoice);
      expect(find.byType(MolStrQrBox), findsNothing);
      expect(find.text(validInvoice), findsNothing);
      expect(find.textContaining('Wallet handoff already attempted'),
          findsOneWidget);
      staleLaunch();
      staleCopy();
      await tester.pumpAndSettle();
      expect(h.launches, hasLength(1));
      expect(h.lookup.callbackCalls, 1);
      expect(find.text('Get Lightning invoice'), findsNothing);
    });
  }
  for (final change in [
    'routing',
    'unready-route',
    'account',
    'credential-ABA',
    'mutating',
    'expiry',
    'inactive-only',
    'recipient'
  ]) {
    testWidgets('Lightning confirmation rejects $change change',
        (tester) async {
      final name = ValueNotifier('Alice');
      addTearDown(name.dispose);
      final h = await _mountHandoff(tester, name: name);
      await _reviewHandoff(tester);
      switch (change) {
        case 'routing':
          h.generation++;
        case 'unready-route':
          h.routeReady = false;
        case 'account':
          h.identity.activePubkey = 'ab' * 32;
        case 'credential-ABA':
          h.identity.credentialGeneration += 2;
        case 'mutating':
          h.identity.mutatingCredentials = true;
        case 'expiry':
          h.clock = h.clock.add(const Duration(days: 1));
        case 'inactive-only':
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        case 'recipient':
          name.value = 'Different recipient context';
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(AlertDialog), matching: _handoffButton));
      await tester.pumpAndSettle();
      expect(h.launches, isEmpty);
      expect(h.lookup.callbackCalls, 1);
      expect(find.byType(MolStrQrBox), findsNothing);
    });
  }
  testWidgets('rapid Lightning callbacks create only one confirmation',
      (tester) async {
    final h = await _mountHandoff(tester);
    final launch = tester.widget<FilledButton>(_handoffButton).onPressed!;
    launch();
    launch();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: _handoffButton));
    await tester.pumpAndSettle();
    expect(h.launches, hasLength(1));
  });
  testWidgets(
      'pending Lightning dispatch stays consumed through parent update and disposal',
      (tester) async {
    final pending = Completer<bool>();
    final name = ValueNotifier('Alice');
    addTearDown(name.dispose);
    final h =
        await _mountHandoff(tester, name: name, launch: (_) => pending.future);
    await _allowHandoff(tester);
    name.value = 'Updated context';
    await tester.pumpAndSettle();
    expect(find.text('Get Lightning invoice'), findsNothing);
    expect(find.byType(MolStrQrBox), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.completeError(StateError('unknown after disposal'));
    await tester.pumpAndSettle();
    expect(h.launches, hasLength(1));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'late Lightning launch result is not attributed to new recipient context',
      (tester) async {
    final pending = Completer<bool>();
    final name = ValueNotifier('Alice');
    addTearDown(name.dispose);
    final h =
        await _mountHandoff(tester, name: name, launch: (_) => pending.future);
    await _allowHandoff(tester);
    name.value = 'Updated context';
    await tester.pumpAndSettle();
    pending.completeError(StateError('unknown old context'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Wallet launch outcome unknown'), findsNothing);
    expect(h.launches, hasLength(1));
  });
  testWidgets(
      'queued Lightning callbacks cannot use a replaced invoice authority',
      (tester) async {
    final h = await _mountHandoff(tester);
    final oldLaunch = tester.widget<FilledButton>(_handoffButton).onPressed!;
    final oldCopy = tester
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy'))
        .onPressed!;
    h.generation++;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    final writes = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') writes.add(call.arguments);
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    oldLaunch();
    oldCopy();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(writes, isEmpty);
    expect(h.launches, isEmpty);
    expect(h.lookup.callbackCalls, 2); // Explicit Retry only.
  });
  testWidgets(
      'proxied Lightning handoff retains acknowledgment and commitment warning',
      (tester) async {
    final h = await _mountHandoff(tester, proxied: true);
    expect(tester.widget<FilledButton>(_handoffButton).onPressed, isNull);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await _reviewHandoff(tester);
    expect(find.textContaining('Provider-proxied invoice: not committed'),
        findsOneWidget);
    expect(h.launches, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
  testWidgets(
      'signer focus interruption returning resumed still permits invoice review',
      (tester) async {
    final h = await _mountHandoff(tester, signingInterruption: () async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    expect(find.byType(MolStrQrBox), findsOneWidget);
    await _reviewHandoff(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(h.launches, isEmpty);
    expect(h.lookup.callbackCalls, 1);
  });
  testWidgets(
      'quote completing while backgrounded never becomes a live invoice on return',
      (tester) async {
    final h = await _mountHandoff(tester, signingInterruption: () async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(find.textContaining('Account or routing changed'), findsOneWidget);
    expect(h.launches, isEmpty);
    expect(h.lookup.callbackCalls, 1);
  });
  testWidgets('Lightning clipboard failure is handled without wallet launch',
      (tester) async {
    final h = await _mountHandoff(tester);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'clipboard-unavailable');
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not copy the invoice'), findsOneWidget);
    expect(h.launches, isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'account mutation during asynchronous Lightning copy check prevents clipboard write',
      (tester) async {
    final h = await _mountHandoff(tester);
    final pending = Completer<void>();
    h.identity.beforeRead = () => pending.future;
    final writes = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') writes.add(call.arguments);
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.text('Copy'));
    await tester.pump();
    h.identity.credentialGeneration++;
    pending.complete();
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(h.launches, isEmpty);
  });
  testWidgets('Lightning confirmation fits compact phone and enlarged text',
      (tester) async {
    final h = await _mountHandoff(tester,
        size: const Size(320, 900), textScale: 1.24);
    await _reviewHandoff(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(h.launches, isEmpty);
    expect(tester.takeException(), isNull);
  });
  for (final change in ['credential', 'routing']) {
    testWidgets(
        'Lightning final asynchronous account check rejects $change race',
        (tester) async {
      final h = await _mountHandoff(tester);
      await _reviewHandoff(tester);
      final pending = Completer<void>();
      h.identity.beforeRead = () => pending.future;
      await tester.tap(find.descendant(
          of: find.byType(AlertDialog), matching: _handoffButton));
      await tester.pump();
      if (change == 'credential') {
        h.identity.credentialGeneration++;
      } else {
        h.generation++;
      }
      pending.complete();
      await tester.pumpAndSettle();
      expect(h.launches, isEmpty);
      expect(h.lookup.callbackCalls, 1);
    });
  }
  testWidgets(
      'revoking proxied acknowledgment invalidates an open Lightning confirmation',
      (tester) async {
    final h = await _mountHandoff(tester, proxied: true);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    final acknowledgment = tester
        .widget<CheckboxListTile>(find.byType(CheckboxListTile))
        .onChanged!;
    await _reviewHandoff(tester);
    acknowledgment(false);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: _handoffButton));
    await tester.pumpAndSettle();
    expect(h.launches, isEmpty);
    expect(find.byType(MolStrQrBox), findsNothing);
  });

  for (final change in ['routing', 'cancellation']) {
    test(
        'acquisition service stops $change during post-sign sender read before callback',
        () async {
      final control = ZapExternalRequestControl();
      var generation = 0;
      var reads = 0;
      final lookup = _StubLookup(
        onDiscovery: (_) => _immediateResponse(200, {
          'callback': 'https://callback.example.net/lnurlp/alice/pay',
          'minSendable': 1000,
          'maxSendable': 1000000,
          'metadata': '[]',
          'allowsNostr': true,
          'nostrPubkey': 'ab' * 32,
        }),
        onCallback: (
                {required callback,
                required amountMsats,
                required requestJson}) =>
            _immediateResponse(200, {'pr': _readFixture('invoice.txt').trim()}),
      );
      var invoiceStageCalls = 0;
      await expectLater(
          acquireExternalWalletZapQuote(
            sats: 21,
            comment: 'Test zap',
            recipientLud16: 'alice@zaptest.example.org',
            recipientPubkeyHex: _recipientPubkey,
            noteEvent: _fixtureEvent('target.json'),
            relays: const ['wss://relay.example.com'],
            readActiveSenderPubkey: () async {
              if (++reads == 2) {
                if (change == 'routing') {
                  generation++;
                } else {
                  control.cancel();
                }
              }
              return _senderPubkey;
            },
            signZapRequest: ({required content, required tags}) async =>
                _fixtureEvent('request.json'),
            discoveryLookupOverride: lookup,
            callbackLookupOverride: lookup,
            routingGenerationOverride: () => generation,
            isRouteReadyOverride: () => true,
            clock: () =>
                DateTime.fromMillisecondsSinceEpoch(1700000100000, isUtc: true),
            control: control,
            onStageChanged: (stage) {
              if (stage == ExternalZapProgressStage.requestingInvoice) {
                invoiceStageCalls++;
              }
            },
          ),
          throwsFormatException);
      expect(lookup.discoveryCalls, 1);
      expect(lookup.callbackCalls, 0);
      expect(invoiceStageCalls, 0);
    });
  }

  void mutateRequest(_HandoffHarness h, String change) {
    switch (change) {
      case 'credential-ABA':
        h.identity.credentialGeneration += 2;
      case 'mutating':
        h.identity.mutatingCredentials = true;
      case 'account':
        h.identity.activePubkey = 'ab' * 32;
      case 'relays':
        h.relays.add('wss://different.example.com');
      case 'routing':
        h.generation++;
    }
  }

  for (final change in ['credential-ABA', 'mutating', 'routing']) {
    testWidgets(
        'obsolete acquisition stops $change during initial account read before discovery',
        (tester) async {
      final h = await _mountHandoff(tester, configure: (h) {
        var reads = 0;
        h.identity.beforeRead = () async {
          if (++reads == 1) mutateRequest(h, change);
        };
      });
      expect(h.lookup.discoveryCalls, 0);
      expect(h.signs, 0);
      expect(h.lookup.callbackCalls, 0);
      expect(h.launches, isEmpty);
      expect(find.byType(MolStrQrBox), findsNothing);
    });
  }
  for (final change in ['credential-ABA', 'mutating', 'account', 'relays']) {
    testWidgets(
        'obsolete acquisition stops $change after discovery before signing',
        (tester) async {
      final h = await _mountHandoff(tester,
          discoveryResult: (h) => mutateRequest(h, change));
      expect(h.lookup.discoveryCalls, 1);
      expect(h.signs, 0);
      expect(h.lookup.callbackCalls, 0);
      expect(h.launches, isEmpty);
      expect(find.byType(MolStrQrBox), findsNothing);
    });
  }
  for (final change in ['credential-ABA', 'mutating', 'relays']) {
    testWidgets(
        'obsolete acquisition withholds signed request after $change during signing',
        (tester) async {
      final h = await _mountHandoff(tester,
          signingResult: (h) => mutateRequest(h, change));
      expect(h.lookup.discoveryCalls, 1);
      expect(h.signs, 1);
      expect(h.lookup.callbackCalls, 0);
      expect(h.launches, isEmpty);
      expect(find.byType(MolStrQrBox), findsNothing);
    });
  }
  testWidgets(
      'obsolete acquisition stops credential mutation during post-sign account read',
      (tester) async {
    final h = await _mountHandoff(tester, signingResult: (h) {
      var reads = 0;
      h.identity.beforeRead = () async {
        if (++reads == 1) h.identity.credentialGeneration += 2;
      };
    });
    expect(h.signs, 1);
    expect(h.lookup.callbackCalls, 0);
    expect(h.launches, isEmpty);
  });
  testWidgets(
      'obsolete acquisition discards a callback already sent without starting another request',
      (tester) async {
    final h = await _mountHandoff(tester,
        callbackResult: (h) => h.identity.credentialGeneration++);
    expect(h.signs, 1);
    expect(h.lookup.callbackCalls, 1);
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(h.launches, isEmpty);
  });
  testWidgets(
      'obsolete acquisition requires explicit Retry to create a fresh request',
      (tester) async {
    var changed = false;
    final h = await _mountHandoff(tester, discoveryResult: (h) {
      if (!changed) {
        changed = true;
        h.identity.credentialGeneration += 2;
      }
    });
    expect(h.signs, 0);
    expect(h.lookup.callbackCalls, 0);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(h.lookup.discoveryCalls, 2);
    expect(h.signs, 1);
    expect(h.lookup.callbackCalls, 1);
    expect(find.byType(MolStrQrBox), findsOneWidget);
    expect(h.launches, isEmpty);
  });
}

class _StubSetup {
  const _StubSetup(this.stub, this.duringSign);
  final _StubLookup stub;
  final void Function()? duringSign;
}

class _DualOriginFakeTor {
  _DualOriginFakeTor._(this.server, this.discoveryPort, this.callbackPort);

  final ServerSocket server;
  final int discoveryPort;
  final int callbackPort;
  final List<Socket> _sockets = [];
  final List<String> resolvedHosts = [];
  final List<String> connectedTargets = [];
  bool rejectResolve = false;

  int get port => server.port;

  static Future<_DualOriginFakeTor> start({
    required int discoveryPort,
    required int callbackPort,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = _DualOriginFakeTor._(server, discoveryPort, callbackPort);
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
        final addressType = buffer[3];
        if (command == 0xf0 && addressType == 3) {
          final len = buffer[4];
          if (buffer.length < 7 + len) return;
          final host = ascii.decode(buffer.sublist(5, 5 + len));
          resolvedHosts.add(host);
          if (rejectResolve) {
            socket.add(const [5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
          } else {
            final ip = host == 'zaptest.example.org'
                ? const [8, 8, 8, 8]
                : const [9, 9, 9, 9];
            socket.add([5, 0, 0, 1, ...ip, 0, 0]);
          }
          stage = 3;
          await socket.flush();
          await socket.close();
        } else if (command == 1 && addressType == 1 && buffer.length >= 10) {
          final ip = buffer.sublist(4, 8).join('.');
          final targetPort = buffer[8] * 256 + buffer[9];
          connectedTargets.add('$ip:$targetPort');
          final remainder = buffer.sublist(10);
          buffer = [];
          final destPort = ip == '8.8.8.8' ? discoveryPort : callbackPort;
          upstream = await Socket.connect(
            InternetAddress.loopbackIPv4,
            destPort,
          );
          _sockets.add(upstream!);
          upstream!.listen(
            socket.add,
            onDone: socket.destroy,
            onError: (_) => socket.destroy(),
          );
          socket.add(const [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 2;
          if (remainder.isNotEmpty) upstream!.add(remainder);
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
