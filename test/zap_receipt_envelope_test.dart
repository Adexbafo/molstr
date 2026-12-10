import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_receipt.dart';
import 'package:molstr/core/payments/zap_receipt_envelope.dart';

void main() {
  NostrEvent sign(String key, int kind, List<List<String>> tags,
          {String content = ''}) =>
      NostrEvent.sign(
          privateKeyHex: key * 32,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: 1700000000);

  final target = sign('11', 1, [], content: 'A note');
  final other = sign('22', 1, [], content: 'Another note');
  final provider = sign('33', 0, []).pubkey;
  final request = sign('44', 9734, [
    ['p', target.pubkey],
    ['e', target.id],
    ['amount', '21000'],
  ]);

  NostrEvent receipt({
    NostrEvent? embedded,
    String key = '33',
    String? recipient,
    String? event,
    String? description,
    List<List<String>> extra = const [],
  }) =>
      sign(key, 9735, [
        ['p', recipient ?? target.pubkey],
        ['e', event ?? target.id],
        [
          'description',
          description ?? jsonEncode((embedded ?? request).toJson())
        ],
        ['bolt11', 'not-even-an-invoice'],
        ...extra,
      ]);

  ZapReceiptEnvelope? inspect(NostrEvent event,
          {NostrEvent? note, String? providerKey}) =>
      inspectZapReceiptEnvelope(
          receipt: event,
          target: note ?? target,
          expectedProvider: providerKey ?? provider);

  test('recognizes only an envelope; it is never a trusted receipt', () {
    final event = receipt(extra: [
      ['P', request.pubkey],
      ['amount', '21000']
    ]);
    final envelope = inspect(event);
    expect(envelope, isNotNull);
    expect(envelope!.request.pubkey, request.pubkey);
    expect(envelope.amountMsats, 21000);
    expect(envelope.invoice, 'not-even-an-invoice');
    expect(validateZapReceipt(event), isNull);
  });

  test('rejects a wrong or forged provider and unverified target', () {
    expect(inspect(receipt(key: '55')), isNull);
    expect(inspect(receipt(), providerKey: '55' * 32), isNull);
    final original = receipt();
    final forged = NostrEvent(
        id: original.id,
        pubkey: original.pubkey,
        createdAt: original.createdAt,
        kind: original.kind,
        tags: original.tags,
        content: 'tampered',
        sig: original.sig);
    expect(inspect(forged), isNull);
    expect(inspect(receipt(), note: other), isNull);
    final badTarget = NostrEvent(
        id: target.id,
        pubkey: target.pubkey,
        createdAt: target.createdAt,
        kind: target.kind,
        tags: target.tags,
        content: 'tampered',
        sig: target.sig);
    expect(inspect(receipt(), note: badTarget), isNull);
    final split = sign(
        '11',
        1,
        [
          ['zap', other.pubkey]
        ],
        content: 'split');
    expect(inspect(receipt(event: split.id), note: split), isNull);
  });

  test('rejects mismatched, missing or repeated security tags', () {
    final mismatchedRequest = sign('44', 9734, [
      ['p', other.pubkey],
      ['e', target.id],
      ['amount', '21000']
    ]);
    final missingEvent = sign('44', 9734, [
      ['p', target.pubkey],
      ['amount', '21000']
    ]);
    final duplicatedAmount = sign('44', 9734, [
      ['p', target.pubkey],
      ['e', target.id],
      ['amount', '21000'],
      ['amount', '1']
    ]);
    for (final event in [
      receipt(recipient: other.pubkey),
      receipt(event: other.id),
      receipt(embedded: mismatchedRequest),
      receipt(embedded: missingEvent),
      receipt(embedded: duplicatedAmount),
      receipt(extra: [
        ['p', target.pubkey]
      ]),
      receipt(extra: [
        ['e', other.id]
      ]),
      receipt(extra: [
        ['description', '{}']
      ]),
      receipt(extra: [
        ['bolt11', 'lnbc1']
      ]),
      receipt(extra: [
        ['amount', '1']
      ]),
      receipt(extra: [
        ['P', other.pubkey]
      ]),
      receipt(extra: [
        ['a', '1:2:3']
      ]),
      receipt(description: 'not json'),
    ]) {
      expect(inspect(event), isNull);
    }
  });

  test('rejects a tampered signed request and invalid amounts', () {
    final json = request.toJson();
    json['content'] = 'forged';
    expect(inspect(receipt(description: jsonEncode(json))), isNull);
    for (final value in ['', '0', '-1', '021000', '9999999999999999999']) {
      final bad = sign('44', 9734, [
        ['p', target.pubkey],
        ['e', target.id],
        ['amount', value]
      ]);
      expect(inspect(receipt(embedded: bad)), isNull);
    }
  });
}
