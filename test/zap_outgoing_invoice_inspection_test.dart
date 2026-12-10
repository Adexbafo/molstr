import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_outgoing_invoice_inspection.dart';

const _dir = 'test/fixtures/zap_validation';
String _fixture(String name) => File('$_dir/$name').readAsStringSync();

void main() {
  final invoice = _fixture('invoice.txt').trim();
  final request = _fixture('request.json');
  final now =
      DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);

  OutgoingZapInvoiceInspection? inspect({
    String? invoiceValue,
    String? requestValue,
    int amount = 21000,
    ZapInvoiceNetwork network = ZapInvoiceNetwork.bitcoin,
    DateTime? at,
  }) =>
      inspectOutgoingZapInvoice(
        invoice: invoiceValue ?? invoice,
        expectedMsats: amount,
        requestJson: requestValue ?? request,
        expectedNetwork: network,
        now: at ?? now,
      );

  test('accepts a real signed fixture and returns only local evidence', () {
    final result = inspect();
    expect(result, isNotNull);
    expect(result!.network, ZapInvoiceNetwork.bitcoin);
    expect(result.paymentHash,
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c');
    expect(result.checkedAt, now);
    expect(inspect(invoiceValue: invoice.toUpperCase()), isNotNull);
  });

  test('rejects incorrect amount, network, exact request and invalid times',
      () {
    expect(inspect(amount: 21001), isNull);
    expect(inspect(amount: 0), isNull);
    expect(inspect(network: ZapInvoiceNetwork.testnet), isNull);
    expect(inspect(invoiceValue: _fixture('testnet.txt').trim()), isNull);
    expect(inspect(invoiceValue: _fixture('wrong-amount.txt').trim()), isNull);
    expect(inspect(invoiceValue: _fixture('wrong-description.txt').trim()),
        isNull);
    expect(inspect(requestValue: '$request '), isNull);
    expect(inspect(requestValue: ''), isNull);
    expect(inspect(requestValue: 'x' * 16385), isNull);
    expect(
        inspect(
            at: DateTime.fromMillisecondsSinceEpoch(1700003602 * 1000,
                isUtc: true)),
        isNull);
    expect(
        inspect(
            at: DateTime.fromMillisecondsSinceEpoch(1699999941 * 1000,
                isUtc: true)),
        isNull);
  });

  test('rejects corrupt checksum and bad signature despite valid checksum', () {
    expect(
        inspect(
            invoiceValue:
                '${invoice.substring(0, invoice.length - 1)}${invoice.endsWith('q') ? 'p' : 'q'}'),
        isNull);
    final decoded = Nip19.decode(invoice);
    final words = List<int>.of(decoded.words);
    // This fixture has an explicit payee key, so its changed signature fails.
    words[words.length - 10] ^= 1;
    expect(inspect(invoiceValue: Nip19.encode(decoded.hrp, words)), isNull);
    words.fillRange(words.length - 104, words.length, 0);
    expect(inspect(invoiceValue: Nip19.encode(decoded.hrp, words)), isNull);
    expect(inspect(invoiceValue: ''), isNull);
    expect(inspect(invoiceValue: 'x' * 4097), isNull);
  });

  test('recovered key is not payee authentication', () {
    // BOLT 11 published vector without an explicit `n` field (CC BY 4.0).
    // A different signature can recover a different key yet still pass these
    // local checks. This result must never be interpreted as payee identity.
    const sample =
        'lnbc20m1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygspp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqhp58yjmdan79s6qqdhdzgynm4zwqd5d7xmw5fk98klysy043l2ahrqs9qrsgq7ea976txfraylvgzuxs8kgcw23ezlrszfnh8r6qtfpr6cxga50aj6txm9rxrydzd06dfeawfk6swupvz4erwnyutnjq7x39ymw6j38gp7ynn44';
    const description =
        'One piece of chocolate cake, one icecream cone, one pickle, one slice of swiss cheese, one slice of salami, one lollypop, one piece of cherry pie, one sausage, one cupcake, and one slice of watermelon';
    final parsed = Nip19.decode(sample);
    final changed = List<int>.of(parsed.words);
    changed[changed.length - 10] ^= 1;
    final altered = Nip19.encode(parsed.hrp, changed);
    OutgoingZapInvoiceInspection? check(String value) =>
        inspectOutgoingZapInvoice(
          invoice: value,
          expectedMsats: 2000000000,
          requestJson: description,
          expectedNetwork: ZapInvoiceNetwork.bitcoin,
          now: DateTime.fromMillisecondsSinceEpoch(1496314658000, isUtc: true),
        );
    expect(check(sample), isNotNull);
    expect(check(altered), isNotNull);
  });

  test('captured time does not make a result current later', () {
    final old = inspect();
    expect(old, isNotNull);
    expect(inspect(at: now.add(const Duration(days: 1))), isNull);
    // A previously obtained result remains a snapshot, never an authority.
    expect(old!.checkedAt, now);
  });
}
