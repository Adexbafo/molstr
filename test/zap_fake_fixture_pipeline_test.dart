import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';

import 'support/zap_fake_async_coordinator.dart';
import 'support/zap_fake_fixture_pipeline.dart';

const _fixtures = 'test/fixtures/zap_validation';
const _expectedSender =
    '2c0b7cf95324a07d05398b240174dc0c2be444d96b159aa6c7f7b1e668680991';
String fixture(String name) => File('$_fixtures/$name').readAsStringSync();
NostrEvent event(String name) => NostrEvent.fromJsonVerified(
    jsonDecode(fixture(name)) as Map<String, dynamic>)!;

String provider({
  String callback = 'https://zaptest.example.org/callback',
  Object min = 1000,
  Object max = 1000000,
  Object allows = true,
  Object nostr =
      'abababababababababababababababababababababababababababababababab',
}) =>
    jsonEncode({
      'callback': callback,
      'minSendable': min,
      'maxSendable': max,
      'metadata': '[]',
      'allowsNostr': allows,
      'nostrPubkey': nostr,
    });

void main() {
  final target = event('target.json');
  final request = event('request.json');
  final invoice = fixture('invoice.txt').trim();
  final time =
      DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);
  NostrEvent profile(String key, String address) => NostrEvent.sign(
        privateKeyHex: key * 32,
        kind: 0,
        createdAt: 1700000001,
        content: jsonEncode({'lud16': address}),
      );
  final recipient = profile('11', 'alice@zaptest.example.org');
  NostrEvent forged(NostrEvent e) => NostrEvent(
        id: e.id,
        pubkey: e.pubkey,
        createdAt: e.createdAt,
        kind: e.kind,
        tags: e.tags,
        content: e.content,
        sig: '0' * 128,
      );

  FakeFixturePipeline harness({
    NostrEvent? note,
    NostrEvent? observedProfile,
    NostrEvent? zap,
    String sender = _expectedSender,
    String? bolt11,
    int providerStatus = 200,
    int invoiceStatus = 200,
    int amount = 21000,
    String? providerBody,
    ZapInvoiceNetwork network = ZapInvoiceNetwork.bitcoin,
    DateTime? requestTime,
    DateTime? invoiceTime,
    String? sentOverride,
    void Function()? onProviderResponse,
    void Function()? beforePublication,
  }) =>
      FakeFixturePipeline(
          target: note ?? target,
          profile: observedProfile ?? recipient,
          request: zap ?? request,
          expectedSender: sender,
          invoice: bolt11 ?? invoice,
          requestTime: requestTime ?? time,
          invoiceTime: invoiceTime ?? time,
          providerStatus: providerStatus,
          invoiceStatus: invoiceStatus,
          amountMsats: amount,
          providerBody: providerBody,
          network: network,
          sentRequestOverride: sentOverride,
          onProviderResponse: onProviderResponse,
          beforePublication: beforePublication);

  Future<void> expectStopped(
      FakeFixturePipeline pipeline, FakeZapStep stoppedAt) async {
    expect(await pipeline.coordinator.run(), FakeZapResult.stopped);
    expect(pipeline.operations.publicationAttempts, 0);
    expect(pipeline.operations.gates[stoppedAt]!.startCount, 1);
    for (final step
        in FakeZapStep.values.skip(FakeZapStep.values.indexOf(stoppedAt) + 1)) {
      expect(pipeline.operations.gates[step]!.startCount, 0, reason: '$step');
    }
  }

  test('real inspectors bind fixtures across fake provider and callback data',
      () async {
    final pipeline = harness();
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.requestInspection, isNotNull);
    expect(pipeline.requestInspection!.requestId, request.id);
    expect(
        pipeline.sentRequestJson, pipeline.requestInspection!.exactRequestJson);
    expect(pipeline.sentRequestJson, fixture('request.json'));
    expect(pipeline.invoiceInspection, isNotNull);
    expect(pipeline.invoiceInspection!.network, ZapInvoiceNetwork.bitcoin);
    expect(pipeline.boundaryChecks, 1);
    expect(pipeline.invoiceFreshAtBoundary, isTrue);
    expect(pipeline.requestFreshAtBoundary, isTrue);
    expect(
        pipeline.operations.publicationAttempts, 1); // counter only, no wallet
  });

  test('provider builder baseline is valid before testing mutations', () async {
    final pipeline = harness(providerBody: provider());
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.invoiceInspection, isNotNull);
    expect(pipeline.operations.publicationAttempts, 1);
  });

  test('forged events, sender mismatch and stale request stop before provider',
      () async {
    for (final pipeline in [
      harness(note: forged(target)),
      harness(observedProfile: forged(recipient)),
      harness(observedProfile: profile('33', 'alice@zaptest.example.org')),
      harness(zap: forged(request)),
      harness(sender: '33' * 32),
      harness(amount: 21001),
      harness(requestTime: time.add(const Duration(hours: 1))),
    ]) {
      await expectStopped(pipeline, FakeZapStep.inspect);
    }
  });

  test('invalid fake provider responses stop before invoice request', () async {
    for (final pipeline in [
      harness(providerStatus: 302),
      harness(providerBody: 'not json'),
      harness(providerBody: 'x' * 16385),
      harness(providerBody: provider(allows: false)),
      harness(providerBody: provider(nostr: 'bad')),
      harness(providerBody: provider(min: 21001)),
      harness(providerBody: provider(max: 20999)),
      harness(providerBody: provider(min: 1.5)),
      harness(providerBody: provider(callback: 'http://127.0.0.1/callback')),
      harness(
          providerBody:
              provider(callback: 'https://another.example.org/callback')),
    ]) {
      await expectStopped(pipeline, FakeZapStep.provider);
    }
  });

  test('fake callback rejects status failure before invoice inspection',
      () async {
    await expectStopped(harness(invoiceStatus: 302), FakeZapStep.invoice);
  });

  test(
      'wrong amount, network, description, checksum and time stop before reservation',
      () async {
    final corrupt =
        '${invoice.substring(0, invoice.length - 1)}${invoice.endsWith('q') ? 'p' : 'q'}';
    final decoded = Nip19.decode(invoice);
    final words = List<int>.of(decoded.words);
    words[words.length - 10] ^= 1;
    final badSignature = Nip19.encode(decoded.hrp, words);
    for (final pipeline in [
      harness(bolt11: fixture('wrong-amount.txt').trim()),
      harness(bolt11: fixture('testnet.txt').trim()),
      harness(bolt11: fixture('wrong-description.txt').trim()),
      harness(bolt11: corrupt),
      harness(bolt11: badSignature),
      harness(network: ZapInvoiceNetwork.testnet),
      harness(invoiceTime: time.add(const Duration(hours: 2))),
      harness(sentOverride: '${fixture('request.json')} '),
    ]) {
      await expectStopped(pipeline, FakeZapStep.verifyInvoice);
    }
  });

  test('changed context after fake provider response stops before callback',
      () async {
    late FakeFixturePipeline pipeline;
    pipeline = harness(onProviderResponse: () => pipeline.revision++);
    expect(await pipeline.coordinator.run(), FakeZapResult.stopped);
    expect(pipeline.operations.gates[FakeZapStep.invoice]!.startCount, 0);
    expect(pipeline.operations.publicationAttempts, 0);
  });

  test('expired invoice stops at the simulated publication boundary', () async {
    late FakeFixturePipeline pipeline;
    pipeline = harness(beforePublication: () {
      pipeline.invoiceTime = time.add(const Duration(hours: 2));
    });
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.invoiceInspection, isNotNull);
    expect(pipeline.invoiceInspection!.checkedAt, time);
    expect(pipeline.boundaryChecks, 1);
    expect(pipeline.invoiceFreshAtBoundary, isFalse);
    expect(pipeline.operations.publicationAttempts, 0);
    expect(pipeline.operations.gates[FakeZapStep.response]!.startCount, 0);
  });

  test('request at its exact accepted age remains valid in the fake gate',
      () async {
    late FakeFixturePipeline pipeline;
    pipeline = harness(beforePublication: () {
      pipeline.invoiceTime = time.add(const Duration(seconds: 501));
    });
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.invoiceFreshAtBoundary, isTrue);
    expect(pipeline.requestFreshAtBoundary, isTrue);
    expect(pipeline.operations.publicationAttempts, 1); // counter only
  });

  test('stale signed request stops even when invoice is still current',
      () async {
    late FakeFixturePipeline pipeline;
    pipeline = harness(beforePublication: () {
      pipeline.invoiceTime = time.add(const Duration(seconds: 502));
    });
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.boundaryChecks, 1);
    expect(pipeline.invoiceFreshAtBoundary, isTrue);
    expect(pipeline.requestFreshAtBoundary, isFalse);
    expect(pipeline.operations.publicationAttempts, 0);
  });

  test('signed request mutation after inspection stops the fake publication',
      () async {
    final mutable = NostrEvent.fromJsonVerified(request.toJson())!;
    final pipeline = harness(
      zap: mutable,
      beforePublication: () => mutable.tags.first[1] = '00' * 32,
    );
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.invoiceFreshAtBoundary, isTrue);
    expect(pipeline.requestFreshAtBoundary, isFalse);
    expect(pipeline.operations.publicationAttempts, 0);
  });

  test('changed callback request bytes stop the fake publication', () async {
    late FakeFixturePipeline pipeline;
    pipeline = harness(beforePublication: () {
      pipeline.sentRequestJson = '${pipeline.sentRequestJson} ';
    });
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.boundaryChecks, 1);
    expect(pipeline.operations.publicationAttempts, 0);
  });

  test('wall-clock rollback stops at the simulated publication boundary',
      () async {
    late FakeFixturePipeline pipeline;
    pipeline = harness(beforePublication: () {
      pipeline.invoiceTime = time.subtract(const Duration(seconds: 1));
    });
    expect(await pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(pipeline.boundaryChecks, 1);
    expect(pipeline.operations.publicationAttempts, 0);
  });
}
