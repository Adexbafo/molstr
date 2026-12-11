import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/lnurl.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_service.dart';

const requestJson = '{"exact":"test request"}';
const timestamp = 1700000000;
final now = DateTime.fromMillisecondsSinceEpoch(timestamp * 1000, isUtc: true);

List<int> _field(int type, List<int> data) =>
    [type, data.length >> 5, data.length & 31, ...data];

List<int> _hashField(int type, List<int> bytes) =>
    _field(type, Nip19.convertBits(data: bytes, from: 8, to: 5, pad: true));

// Synthetic invoices intentionally have a zero signature: passing preflight
// never implies BOLT11 signature validity, payee identity, or payment safety.
String invoice({
  String hrp = 'lnbc210n',
  String description = requestJson,
  int created = timestamp,
  bool paymentHash = true,
  bool descriptionHash = true,
  List<int> extraFields = const [],
}) {
  final words = <int>[
    for (var i = 6; i >= 0; i--) (created >> (i * 5)) & 31,
    if (paymentHash) ..._hashField(1, List.filled(32, 7)),
    if (descriptionHash)
      ..._hashField(23, sha256.convert(utf8.encode(description)).bytes),
    ...extraFields,
    ...List.filled(104, 0),
  ];
  return Nip19.encode(hrp, words);
}

void check(String value,
    {int expected = 21000, String description = requestJson, DateTime? at}) {
  preflightZapInvoice(
    invoice: value,
    expectedMsats: expected,
    requestJson: description,
    now: at ?? now,
  );
}

void main() {
  test('checks real BOLT11 specification invoice and exact description hash',
      () {
    const example =
        'lnbc20m1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygspp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqhp58yjmdan79s6qqdhdzgynm4zwqd5d7xmw5fk98klysy043l2ahrqs9qrsgq7ea976txfraylvgzuxs8kgcw23ezlrszfnh8r6qtfpr6cxga50aj6txm9rxrydzd06dfeawfk6swupvz4erwnyutnjq7x39ymw6j38gp7ynn44';
    const description =
        'One piece of chocolate cake, one icecream cone, one pickle, one slice of swiss cheese, one slice of salami, one lollypop, one piece of cherry pie, one sausage, one cupcake, and one slice of watermelon';
    check(example,
        expected: 2000000000,
        description: description,
        at: DateTime.fromMillisecondsSinceEpoch(1496314658000, isUtc: true));
  });

  test('checks exact millisatoshi amounts and bitcoin network prefixes', () {
    for (final hrp in [
      'lnbc210n',
      'lntb210n',
      'lnbcrt210n',
      'lntbs210n',
      'lnbc210000p'
    ]) {
      check(invoice(hrp: hrp));
    }
    check(invoice(hrp: 'lnbc1'), expected: 100000000000);
    check(invoice(hrp: 'lnbc1m'), expected: 100000000);
    check(invoice(hrp: 'lnbc1u'), expected: 100000);
    for (final hrp in [
      'lnbc',
      'lnbc0n',
      'lnbc0210n',
      'lnbc210001p',
      'lnxx210n',
      'lnbc9999999999999999999999999'
    ]) {
      expect(() => check(invoice(hrp: hrp)), throwsFormatException);
    }
    expect(() => check(invoice(), expected: 21001), throwsFormatException);
    expect(() => check(invoice(), expected: 0), throwsFormatException);
  });

  test('checks checksum and case; it does not verify the signature', () {
    final sample = invoice();
    check(sample.toUpperCase());
    expect(
        () => check(
            '${sample.substring(0, sample.length - 1)}${sample.endsWith('q') ? 'p' : 'q'}'),
        throwsFormatException);
    expect(() => check('L${sample.substring(1)}'), throwsFormatException);
    expect(() => check('a' * 4097), throwsFormatException);
  });

  test('rejects missing, conflicting or duplicate commitment fields', () {
    for (final value in [
      invoice(paymentHash: false),
      invoice(descriptionHash: false),
      invoice(description: '$requestJson '),
      invoice(extraFields: _hashField(1, List.filled(32, 7))),
      invoice(extraFields: _hashField(23, List.filled(32, 8))),
      invoice(extraFields: _field(13, [1])),
      invoice(extraFields: [23, 1, 0, 1]),
    ]) {
      expect(() => check(value), throwsFormatException);
    }
  });

  test('rejects expired, future-dated and duplicate expiry values', () {
    expect(() => check(invoice(), at: now.add(const Duration(seconds: 3600))),
        throwsFormatException);
    expect(
        () => check(invoice(created: timestamp + 61)), throwsFormatException);
    check(invoice(created: timestamp + 60));
    expect(
        () => check(invoice(extraFields: [
              ..._field(6, [1]),
              ..._field(6, [2])
            ])),
        throwsFormatException);
    expect(
        () => check(invoice(extraFields: _field(6, [1])),
            at: now.add(const Duration(seconds: 1))),
        throwsFormatException);
  });

  test(
    'fetchZapInvoice enforces pinned callback lookup, exact commitment, mainnet, and real BOLT11 signature',
    () async {
      const fixtureDir = 'test/fixtures/zap_validation';
      final rawRequest = File('$fixtureDir/request.json').readAsStringSync();
      final signedRequest = NostrEvent.fromJsonVerified(
        jsonDecode(rawRequest) as Map<String, dynamic>,
      )!;
      final validInvoice =
          File('$fixtureDir/invoice.txt').readAsStringSync().trim();
      final wrongAmountInvoice =
          File('$fixtureDir/wrong-amount.txt').readAsStringSync().trim();
      final wrongDescInvoice =
          File('$fixtureDir/wrong-description.txt').readAsStringSync().trim();
      final testnetInvoice =
          File('$fixtureDir/testnet.txt').readAsStringSync().trim();
      final fixtureNow = DateTime.fromMillisecondsSinceEpoch(
        1700000100 * 1000,
        isUtc: true,
      );

      final params = LnurlPayParams(
        callback: 'https://example.com/callback',
        minSendable: 1000,
        maxSendable: 100000,
        metadata: '[]',
        allowsNostr: true,
        nostrPubkey: 'ab' * 32,
      );
      var calls = 0;

      ZapInvoiceCallbackLookup callbackReturning(String pr) =>
          _FakeCallbackLookup(({
            required callback,
            required amountMsats,
            required requestJson,
          }) {
            calls++;
            expect(callback.toString(), 'https://example.com/callback');
            expect(amountMsats, 21000);
            expect(requestJson, jsonEncode(signedRequest.toJson()));
            return ZapProviderLookupResponse(
              statusCode: 200,
              body: jsonEncode({'pr': pr}),
            );
          });

      expect(
        await fetchZapInvoice(
          params: params,
          zapRequest: signedRequest,
          amountMsats: 21000,
          callbackLookup: callbackReturning(validInvoice.toUpperCase()),
          clock: () => fixtureNow,
        ),
        validInvoice,
      );

      // Synthetic zero-signature invoice passes preflight checksum/commitment
      // but MUST be rejected by fetchZapInvoice's native BOLT11 signature check.
      final unsignedSynthetic = invoice(
        hrp: 'lnbc210n',
        description: jsonEncode(signedRequest.toJson()),
        created: 1700000100,
      );
      await expectLater(
        fetchZapInvoice(
          params: params,
          zapRequest: signedRequest,
          amountMsats: 21000,
          callbackLookup: callbackReturning(unsignedSynthetic),
          clock: () => fixtureNow,
        ),
        throwsFormatException,
      );
      await expectLater(
        fetchZapInvoice(
          params: params,
          zapRequest: signedRequest,
          amountMsats: 21000,
          callbackLookup: callbackReturning(wrongAmountInvoice),
          clock: () => fixtureNow,
        ),
        throwsFormatException,
      );
      await expectLater(
        fetchZapInvoice(
          params: params,
          zapRequest: signedRequest,
          amountMsats: 21000,
          callbackLookup: callbackReturning(wrongDescInvoice),
          clock: () => fixtureNow,
        ),
        throwsFormatException,
      );
      await expectLater(
        fetchZapInvoice(
          params: params,
          zapRequest: signedRequest,
          amountMsats: 21000,
          callbackLookup: callbackReturning(testnetInvoice),
          clock: () => fixtureNow,
        ),
        throwsFormatException,
      );
      await expectLater(
        fetchZapInvoice(
          params: params,
          zapRequest: signedRequest,
          amountMsats: 22000,
          callbackLookup: callbackReturning(validInvoice),
          clock: () => fixtureNow,
        ),
        throwsFormatException,
      );
      expect(calls, 5);
    },
  );
}

class _FakeCallbackLookup implements ZapInvoiceCallbackLookup {
  _FakeCallbackLookup(this._handler);

  final ZapProviderLookupResponse Function({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) _handler;

  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) =>
      _ImmediateOp(
        Future<ZapProviderLookupResponse>.sync(
          () => _handler(
            callback: callback,
            amountMsats: amountMsats,
            requestJson: requestJson,
          ),
        ),
      );
}

class _ImmediateOp implements ZapProviderLookupOperation {
  _ImmediateOp(this.result);

  @override
  final Future<ZapProviderLookupResponse> result;

  @override
  void cancel() {}
}
