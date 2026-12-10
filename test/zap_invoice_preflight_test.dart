import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/lnurl.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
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

  test('LNURL response must commit to the exact request and amount', () async {
    final request = NostrEvent.sign(
      privateKeyHex: '11' * 32,
      kind: 9734,
      content: 'test',
      tags: [
        ['p', '22' * 32],
        ['amount', '21000'],
      ],
    );
    const params = LnurlPayParams(
        callback: 'https://example.com/callback',
        minSendable: 1000,
        maxSendable: 100000,
        metadata: '[]',
        allowsNostr: true);
    var calls = 0;
    MockClient server({String hrp = 'lnbc210n', bool wrongRequest = false}) =>
        MockClient((incoming) async {
          calls++;
          final exact = incoming.url.queryParameters['nostr']!;
          expect(exact, jsonEncode(request.toJson()));
          expect(incoming.url.queryParameters['amount'], '21000');
          final value = invoice(
              hrp: hrp,
              description: wrongRequest ? '$exact ' : exact,
              created: DateTime.now().millisecondsSinceEpoch ~/ 1000);
          return http.Response(jsonEncode({'pr': value}), 200);
        });
    expect(
        await fetchZapInvoice(
            params: params,
            zapRequest: request,
            amountMsats: 21000,
            client: server()),
        startsWith('lnbc'));
    await expectLater(
        fetchZapInvoice(
            params: params,
            zapRequest: request,
            amountMsats: 21000,
            client: server(hrp: 'lnbc211n')),
        throwsFormatException);
    await expectLater(
        fetchZapInvoice(
            params: params,
            zapRequest: request,
            amountMsats: 21000,
            client: server(wrongRequest: true)),
        throwsFormatException);
    await expectLater(
        fetchZapInvoice(
            params: params,
            zapRequest: request,
            amountMsats: 22000,
            client: server()),
        throwsFormatException);
    expect(calls, 3);
  });
}
