// ignore_for_file: experimental_member_use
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
import 'package:molstr/core/payments/zap_nwc_journal_continuity.dart';
import 'package:molstr/core/payments/zap_nwc_response_inspection.dart';
import 'package:ndk/shared/nips/nip44/nip44.dart' as nip44;

import 'zap_recovery_observation.dart';

class _FileContinuityStorage implements ZapJournalContinuityStorage {
  _FileContinuityStorage(this.filePath);

  final String filePath;

  @override
  Future<String?> readContinuityId() async {
    final file = File(filePath);
    if (!file.existsSync()) return null;
    return file.readAsStringSync();
  }

  @override
  Future<void> writeContinuityId(String continuityId) async {
    File(filePath)
      ..createSync(exclusive: true)
      ..writeAsStringSync(continuityId, flush: true);
  }
}

// Purely synthetic. This invoice is deliberately not a valid BOLT11 invoice.
// The keys are public fixtures; they must never be used for accounts or funds.
const _invoice = 'test-only-not-an-invoice';
const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
const _walletKey =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _otherWalletKey =
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
const _clientKey =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void main() {
  final env = Platform.environment;
  final phase = env['MOLSTR_SMOKE_PHASE'];
  final socketPath = env['MOLSTR_SMOKE_SOCKET'];
  final token = env['MOLSTR_SMOKE_TOKEN'];
  final directory = env['MOLSTR_SLICE_DIR'];
  final boundary = env['MOLSTR_SLICE_BOUNDARY'] ?? 'reserved';
  final port = int.tryParse(env['MOLSTR_SLICE_PORT'] ?? '');
  final enabled = Platform.isLinux &&
      (phase == 'sender' || phase == 'observer') &&
      socketPath != null &&
      token != null &&
      directory != null &&
      (boundary == 'reserved' ||
          boundary == 'subscribed' ||
          boundary == 'published' ||
          boundary == 'response') &&
      port != null &&
      port > 0 &&
      port <= 65535;

  test('real reservation after NWC preparation survives worker kill', () async {
    final idFile = File('$directory/expected-id');
    final continuity = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: directory!,
      continuityStorage: _FileContinuityStorage('$directory/continuity-anchor'),
    );
    Socket? responseCheckpoint;
    StreamIterator<List<int>>? responseInput;
    final connection = NwcConnection(
      walletPubkey: bip340.getPublicKey(_walletKey),
      relays: ['ws://127.0.0.1:$port'],
      secret: _clientKey,
    );

    Future<Socket> checkpoint() async {
      final socket = await Socket.connect(
        InternetAddress(socketPath!, type: InternetAddressType.unix),
        0,
      );
      socket.writeln(jsonEncode({'token': token, 'phase': phase, 'pid': pid}));
      await socket.flush();
      return socket;
    }

    if (phase == 'sender') {
      final initial = await continuity.openExisting();
      expect(initial.status, ZapNwcJournalContinuityStatus.uninitialized);
      final provisioned = await continuity.provisionFirstTime();
      expect(provisioned.status, ZapNwcJournalContinuityStatus.ready);
      final journal = provisioned.journal!;
      final response = await sendNwcRequest(
        connection: connection,
        relayService: RelayService(),
        method: 'pay_invoice',
        params: {'invoice': _invoice},
        publicationControl: NwcPublicationControl(),
        relayRoute: NwcRelayRoute.loopbackForTesting(),
        // Only post-publication fixtures may pass this gate. They use
        // disposable keys, a loopback relay and a deliberately invalid invoice.
        beforePublicationAttempt: () =>
            boundary == 'published' || boundary == 'response',
        beforePublish: (id) async {
          expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(id), isTrue);
          final result = await journal.reserve(
            network: ZapInvoiceNetwork.bitcoin,
            paymentHash: _hash,
            walletPubkey: connection.walletPubkey,
            requestId: id,
          );
          expect(result, ZapNwcJournalResult.reserved);
          // A private disposable sidecar allows the fresh observer to compare
          // the exact signed request ID without putting it into process logs.
          idFile.createSync(exclusive: true);
          idFile.writeAsStringSync(id, flush: true);
          if (boundary == 'response') {
            // A fake signer in THIS test process prepares fixture replies before
            // publication. The relay releases them only after observing EVENT.
            // This is not a separate wallet process and cannot pay anything.
            Future<void> writeReply(
              String fileName,
              String signer,
              String taggedRequestId,
              String preimage,
            ) async {
              final body = jsonEncode({
                'result_type': 'pay_invoice',
                'result': {'preimage': preimage},
              });
              final cipher = await nip44.Nip44.encryptMessage(
                body,
                signer,
                connection.clientPubkey,
              );
              final reply = NostrEvent.sign(
                privateKeyHex: signer,
                kind: kNwcResponseKind,
                content: cipher,
                tags: [
                  ['p', connection.clientPubkey],
                  ['e', taggedRequestId],
                ],
              );
              final file = File('$directory/$fileName');
              file.createSync(exclusive: true);
              file.writeAsStringSync(jsonEncode(reply.toJson()), flush: true);
            }

            // Invalid replies carry distinct preimages. If accepted they
            // cannot pass the subsequent matching-preimage check by accident.
            await writeReply('wrong-signer.json', 'cc' * 32, id, '66' * 32);
            await writeReply(
              'wrong-request.json',
              _walletKey,
              '34' * 32,
              '77' * 32,
            );
            await writeReply('fake-response.json', _walletKey, id, '55' * 32);
          }
          final socket = await checkpoint();
          if (boundary == 'response') {
            // Keep this authenticated IPC stream open for a second checkpoint
            // AFTER the real transport returns the correlated fake response.
            responseInput = StreamIterator<List<int>>(socket);
            expect(await responseInput!.moveNext(), isTrue);
            expect(responseInput!.current, [1]);
            responseCheckpoint = socket;
            return true;
          }
          if (boundary == 'subscribed' || boundary == 'published') {
            // The supervisor releases preparation, then kills this process
            // either while subscribed or after its loopback EVENT is observed.
            expect(await socket.first, [1]);
            await socket.close();
            return true;
          }
          // The pre-connection test kills this process while the REAL callback
          // is blocked, after reserve returned and before preparation returns.
          await Completer<void>().future;
          await socket.close();
          return false;
        },
      );
      if (boundary != 'response') {
        fail('Sender must be killed at the reservation checkpoint.');
      }
      final expectedId = idFile.readAsStringSync();
      expect(response?.requestId, expectedId);
      expect(
        inspectZapNwcResponse(
          response: response,
          expectedRequestId: expectedId,
          expectedPaymentHash: _hash,
        ),
        ZapNwcResponseObservation.matchingPreimage,
      );
      final socket = responseCheckpoint;
      expect(socket, isNotNull);
      socket!.writeln('ZAP_FAKE_RESPONSE_OBSERVED');
      await socket.flush();
      // This is the post-response checkpoint. No response outcome is persisted.
      await Completer<void>().future;
      fail('Sender must be killed after observing the fake response.');
    }

    final reopened = await continuity.openExisting();
    expect(reopened.status, ZapNwcJournalContinuityStatus.ready);
    expect(
      (await continuity.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );
    final journal = reopened.journal!;

    final expectedId = idFile.readAsStringSync();
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedId), isTrue);
    final observation = await journal.lookup(
      network: ZapInvoiceNetwork.bitcoin,
      paymentHash: _hash,
    );
    expect(observation.status, ZapNwcJournalLookupStatus.found);
    expect(observation.walletPubkey, connection.walletPubkey);
    expect(observation.matchesWallet(connection.walletPubkey), isTrue);
    expect(
      observation.matchesWallet(bip340.getPublicKey(_otherWalletKey)),
      isFalse,
    );
    expect(observation.requestId, expectedId);
    expect(observeRecovery(observation), TestRecoveryObservation.unknown);
    if (boundary == 'published' || boundary == 'response') {
      final raw =
          jsonDecode(File('$directory/observed-event.json').readAsStringSync())
              as Map<String, dynamic>;
      final event = NostrEvent.fromJsonVerified(raw);
      expect(event, isNotNull);
      expect(event!.id, expectedId);
      expect(event.kind, kNwcRequestKind);
      expect(event.pubkey, connection.clientPubkey);
      expect(
        event.tags.any(
          (tag) =>
              tag.length == 2 &&
              tag[0] == 'p' &&
              tag[1] == connection.walletPubkey,
        ),
        isTrue,
      );
      expect(
        event.tags.any(
          (tag) =>
              tag.length == 2 && tag[0] == 'encryption' && tag[1] == 'nip44_v2',
        ),
        isTrue,
      );
      expect(
        NostrEvent.fromJsonVerified({...raw, 'content': 'tampered'}),
        isNull,
      );
      expect(NostrEvent.fromJsonVerified({...raw, 'sig': '00' * 64}), isNull);
      final decrypted = await nip44.Nip44.decryptMessage(
        event.content,
        _walletKey,
        event.pubkey,
      );
      final payload = jsonDecode(decrypted) as Map<String, dynamic>;
      expect(payload['method'], 'pay_invoice');
      expect(payload['params'], {'invoice': _invoice});
    }
    // Explicit test-only duplicate probes (both original wallet and a switched
    // wallet), not automatic recovery or a retry.
    for (final probeWalletSecret in [_walletKey, _otherWalletKey]) {
      final probeConnection = NwcConnection(
        walletPubkey: bip340.getPublicKey(probeWalletSecret),
        relays: ['ws://127.0.0.1:$port'],
        secret: _clientKey,
      );
      ZapNwcJournalResult? duplicate;
      await expectLater(
        sendNwcRequest(
          connection: probeConnection,
          relayService: RelayService(),
          method: 'pay_invoice',
          params: {'invoice': _invoice},
          publicationControl: NwcPublicationControl(),
          relayRoute: NwcRelayRoute.loopbackForTesting(),
          beforePublicationAttempt: () => false,
          beforePublish: (id) async {
            duplicate = await journal.reserve(
              network: ZapInvoiceNetwork.bitcoin,
              paymentHash: _hash,
              walletPubkey: probeConnection.walletPubkey,
              requestId: id,
            );
            return duplicate == ZapNwcJournalResult.reserved;
          },
        ),
        throwsA(isA<NwcRequestPreparationFailed>()),
      );
      expect(duplicate, ZapNwcJournalResult.duplicate);
    }
    final stillFound = await journal.lookup(
      network: ZapInvoiceNetwork.bitcoin,
      paymentHash: _hash,
    );
    expect(stillFound.status, ZapNwcJournalLookupStatus.found);
    expect(stillFound.walletPubkey, connection.walletPubkey);
    expect(stillFound.requestId, expectedId);
    final socket = await checkpoint();
    // Keep this observer alive until the supervisor authenticates its PID.
    expect(await socket.first, [1]);
    await socket.close();
  }, skip: !enabled, timeout: const Timeout(Duration(minutes: 3)));
}
