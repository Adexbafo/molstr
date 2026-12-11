// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bip340/bip340.dart' as bip340;
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;
import 'package:shared_preferences/shared_preferences.dart';

import 'zap_guarded_fixture_coordinator.dart';
import 'zap_loopback_nwc_bridge.dart';
import 'zap_recovery_observation.dart';

const _sender =
    '2c0b7cf95324a07d05398b240174dc0c2be444d96b159aa6c7f7b1e668680991';
const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
const _discoveryCert = 'test/fixtures/zap_tls/test-cert.pem';
const _discoveryKey = 'test/fixtures/zap_tls/test-only-key.pem';
const _callbackCert = 'test/fixtures/zap_tls/test-callback-cert.pem';
const _callbackKey = 'test/fixtures/zap_tls/test-callback-only-key.pem';

void main() {
  final env = Platform.environment;
  final phase = env['MOLSTR_SMOKE_PHASE'];
  final endpoint = env['MOLSTR_SMOKE_SOCKET'];
  final token = env['MOLSTR_SMOKE_TOKEN'];
  final directory = env['MOLSTR_CANDIDATE_DIR'];
  final boundary = env['MOLSTR_CANDIDATE_BOUNDARY'];
  final port = int.tryParse(env['MOLSTR_CANDIDATE_PORT'] ?? '');
  final enabled = Platform.isLinux &&
      directory != null &&
      endpoint != null &&
      token != null &&
      (phase == 'sender' || phase == 'observer') &&
      (boundary == 'pre' || boundary == 'post') &&
      port != null &&
      port > 0 &&
      port <= 65535;

  test(
    'guarded coordinator candidate with pinned cross-host TLS survives worker kill across surviving loopback relay',
    () async {
      String fixture(String name) =>
          File('test/fixtures/zap_validation/$name').readAsStringSync();
      NostrEvent event(String name) => NostrEvent.fromJsonVerified(
            jsonDecode(fixture(name)) as Map<String, dynamic>,
          )!;
      final invoice = fixture('invoice.txt').trim();
      final requestEvent = event('request.json');
      final profile = NostrEvent.sign(
        privateKeyHex: '11' * 32,
        kind: 0,
        createdAt: 1700000001,
        content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
      );
      final wallNow = DateTime.fromMillisecondsSinceEpoch(
        1700000100 * 1000,
        isUtc: true,
      );

      final discoveryServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain(_discoveryCert)
          ..usePrivateKey(_discoveryKey),
      );
      discoveryServer.listen((incoming) async {
        incoming.response.write(
          jsonEncode({
            'callback': 'https://callback.example.net/lnurlp/alice/pay',
            'minSendable': 1000,
            'maxSendable': 1000000,
            'metadata': '[]',
            'allowsNostr': true,
            'nostrPubkey': 'ab' * 32,
          }),
        );
        await incoming.response.close();
      });
      final callbackServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain(_callbackCert)
          ..usePrivateKey(_callbackKey),
      );
      callbackServer.listen((incoming) async {
        expect(incoming.uri.queryParameters['amount'], '21000');
        expect(
          incoming.uri.queryParameters['nostr'],
          jsonEncode(requestEvent.toJson()),
        );
        incoming.response.write(jsonEncode({'status': 'OK', 'pr': invoice}));
        await incoming.response.close();
      });
      addTearDown(() => discoveryServer.close(force: true));
      addTearDown(() => callbackServer.close(force: true));

      SharedPreferences.setMockInitialValues({});
      final torService = TorProxyService(
        preferences: await SharedPreferences.getInstance(),
      );
      final trusted = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(_discoveryCert)
        ..setTrustedCertificates(_callbackCert);
      final lookup = ZapProviderHttpsLookup.forTesting(
        routing: torService,
        resolveHost: (host) async => [
          InternetAddress(
              host == 'zaptest.example.org' ? '8.8.8.8' : '9.9.9.9'),
        ],
        connect: (address, _) => Socket.startConnect(
          InternetAddress.loopbackIPv4,
          address.address == '8.8.8.8'
              ? discoveryServer.port
              : callbackServer.port,
        ),
        securityContext: trusted,
        environmentProxy: (_) => 'DIRECT',
      );
      final resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => torService.routingGeneration,
        clock: () => wallNow,
      );

      final journal = ZapNwcAttemptJournal('$directory/attempts.sqlite');
      final hold = Completer<void>();
      GuardedFixtureInput buildAttempt({Future<void>? holdAfterReserve}) =>
          GuardedFixtureInput(
            target: event('target.json'),
            profile: profile,
            request: requestEvent,
            expectedSender: _sender,
            amountMsats: 21000,
            network: ZapInvoiceNetwork.bitcoin,
            context: GuardedFixtureContext(
              sender: _sender,
              profileId: profile.id,
              wallTime: wallNow,
            ),
            resolver: resolver,
            callbackLookup: lookup,
            routingGeneration: () => torService.routingGeneration,
            journal: journal,
            loopbackPort: port,
            holdAfterReserve: holdAfterReserve,
            timeout: const Duration(seconds: 60),
            responseTimeout: const Duration(seconds: 50),
          );

      final owner = GuardedFixtureOwner();
      final idFile = File('$directory/expected-id');

      Future<Socket> checkpoint() async {
        final socket = await Socket.connect(
          InternetAddress(endpoint!, type: InternetAddressType.unix),
          0,
        );
        socket.writeln(
          jsonEncode({'token': token, 'phase': phase, 'pid': pid}),
        );
        await socket.flush();
        return socket;
      }

      if (phase == 'sender') {
        expect(await journal.initializeNew(), ZapNwcJournalResult.created);
        final attempt = buildAttempt(holdAfterReserve: hold.future);
        unawaited(owner.start(owner.issue(), attempt));
        await attempt.reservationReturned.future
            .timeout(const Duration(seconds: 10));
        expect(attempt.reservationResult, ZapNwcJournalResult.reserved);
        expect(
          RegExp(r'^[0-9a-f]{64}$').hasMatch(attempt.signedRequestId ?? ''),
          isTrue,
        );
        idFile.createSync(exclusive: true);
        idFile.writeAsStringSync(attempt.signedRequestId!, flush: true);
        final socket = await checkpoint();
        if (boundary == 'post') {
          expect(await socket.first, [1]);
          await socket.close();
          hold.complete();
        }
        await Completer<void>().future;
        fail('sender must be killed by supervisor');
      }

      final expectedId = idFile.readAsStringSync();
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedId), isTrue);
      final row = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(row.status, ZapNwcJournalLookupStatus.found);
      expect(row.requestId, expectedId);
      expect(observeRecovery(row), TestRecoveryObservation.unknown);

      if (boundary == 'post') {
        final raw = jsonDecode(
          File('$directory/observed-event.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        final observed = NostrEvent.fromJsonVerified(raw);
        expect(observed, isNotNull);
        expect(observed!.id, expectedId);
        expect(observed.kind, kNwcRequestKind);
        expect(observed.pubkey, bip340.getPublicKey(testClientSecret));
        final walletPubkey = bip340.getPublicKey(testWalletSecret);
        expect(
          observed.tags.any(
            (tag) => tag.length == 2 && tag[0] == 'p' && tag[1] == walletPubkey,
          ),
          isTrue,
        );
        expect(
          observed.tags.any(
            (tag) =>
                tag.length == 2 &&
                tag[0] == 'encryption' &&
                tag[1] == 'nip44_v2',
          ),
          isTrue,
        );
        expect(
          NostrEvent.fromJsonVerified({...raw, 'content': 'tampered'}),
          isNull,
        );
        final decrypted = await nip44.Nip44.decryptMessage(
          observed.content,
          testWalletSecret,
          observed.pubkey,
        );
        final payload = jsonDecode(decrypted) as Map<String, dynamic>;
        expect(payload['method'], 'pay_invoice');
        expect(payload['params'], {'invoice': invoice});
      }

      // Explicit duplicate probe through the guarded candidate (including real
      // pinned cross-host TLS discovery/callback), not automatic recovery.
      final duplicateAttempt = buildAttempt();
      expect(
        await owner.start(owner.issue(), duplicateAttempt),
        GuardedFixtureResult.unknown,
      );
      expect(duplicateAttempt.reservationResult, ZapNwcJournalResult.duplicate);
      expect(duplicateAttempt.finalGateCalls, 0);
      final stillFound = await journal.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(stillFound.status, ZapNwcJournalLookupStatus.found);
      expect(stillFound.requestId, expectedId);

      final socket = await checkpoint();
      expect(await socket.first, [1]);
      await socket.close();
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
