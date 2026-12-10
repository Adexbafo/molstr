import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_outgoing_request_inspection.dart';

const directory = 'test/fixtures/zap_validation';
NostrEvent event(String name) => NostrEvent.fromJsonVerified(
    jsonDecode(File('$directory/$name').readAsStringSync())
        as Map<String, dynamic>)!;

void main() {
  final note = event('target.json');
  final request = event('request.json');
  final now =
      DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);
  NostrEvent sign(String key, int kind, String content, List<List<String>> tags,
          {int createdAt = 1700000001}) =>
      NostrEvent.sign(
          privateKeyHex: key * 32,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: createdAt);
  final profile =
      sign('11', 0, jsonEncode({'lud16': 'alice@zaptest.example.org'}), []);
  NostrEvent requestWith(List<List<String>> tags,
          {int createdAt = 1700000001}) =>
      sign('44', 9734, 'Test zap', tags, createdAt: createdAt);

  OutgoingZapRequestInspection? inspect({
    NostrEvent? target,
    NostrEvent? recipient,
    NostrEvent? zap,
    String? sender,
    int amount = 21000,
    DateTime? at,
  }) =>
      inspectOutgoingZapRequest(
        target: target ?? note,
        recipientProfile: recipient ?? profile,
        zapRequest: zap ?? request,
        expectedSenderPubkey: sender ?? request.pubkey,
        expectedMsats: amount,
        now: at ?? now,
      );

  test('binds signed note, observed profile, sender, request and exact amount',
      () {
    final result = inspect();
    expect(result, isNotNull);
    expect(result!.targetId, note.id);
    expect(result.recipientPubkey, note.pubkey);
    expect(result.profileId, profile.id);
    expect(result.requestId, request.id);
    expect(result.senderPubkey, request.pubkey);
    expect(result.amountMsats, 21000);
    expect(result.providerUri.toString(),
        'https://zaptest.example.org/.well-known/lnurlp/alice');
    expect(result.exactRequestJson,
        File('$directory/request.json').readAsStringSync());
  });

  test('rejects mismatched sender, recipient, note and amount', () {
    expect(inspect(sender: '33' * 32), isNull);
    expect(inspect(sender: 'invalid'), isNull);
    expect(inspect(amount: 21001), isNull);
    expect(inspect(amount: 0), isNull);
    expect(
        inspect(
            recipient: sign('33', 0,
                jsonEncode({'lud16': 'alice@zaptest.example.org'}), [])),
        isNull);
    final different = sign('11', 1, 'another note', []);
    expect(inspect(target: different), isNull);
    expect(
        inspect(
            recipient:
                sign('11', 0, jsonEncode({'lud16': 'alice@localhost'}), [])),
        isNull);
  });

  test('rejects missing, duplicated and extended binding tags', () {
    for (final tags in [
      <List<String>>[],
      [
        ['p', note.pubkey],
        ['e', note.id],
        ['amount', '21000'],
        ['amount', '21000']
      ],
      [
        ['p', note.pubkey],
        ['p', note.pubkey],
        ['e', note.id],
        ['amount', '21000']
      ],
      [
        ['p', note.pubkey, 'extra'],
        ['e', note.id],
        ['amount', '21000']
      ],
      [
        ['p', note.pubkey],
        ['e', note.id],
        ['amount', '021000']
      ],
      [
        ['p', note.pubkey],
        ['e', note.id],
        ['amount', '21000'],
        ['a', 'x']
      ],
      [
        ['p', note.pubkey],
        ['e', note.id],
        ['amount', '21000'],
        ['P', 'x']
      ],
      [
        ['p', note.pubkey],
        ['e', note.id],
        ['amount', '21000'],
        ['lnurl', 'x']
      ],
      [
        ['p', note.pubkey],
        ['e', note.id],
        ['amount', '21000'],
        ['k', '1']
      ],
    ]) {
      expect(inspect(zap: requestWith(tags)), isNull);
    }
  });

  test('rejects bad signature, stale and future-dated request', () {
    final json = request.toJson()..['sig'] = '0' * 128;
    final invalid = NostrEvent(
      id: json['id'] as String,
      pubkey: json['pubkey'] as String,
      createdAt: json['created_at'] as int,
      kind: json['kind'] as int,
      tags: request.tags,
      content: json['content'] as String,
      sig: json['sig'] as String,
    );
    expect(inspect(zap: invalid), isNull);
    expect(inspect(zap: requestWith(request.tags, createdAt: 1700000100 - 601)),
        isNull);
    expect(inspect(zap: requestWith(request.tags, createdAt: 1700000100 + 61)),
        isNull);
    expect(inspect(zap: requestWith(request.tags, createdAt: 1700000100 - 600)),
        isNotNull);
    expect(inspect(zap: requestWith(request.tags, createdAt: 1700000100 + 60)),
        isNotNull);
  });

  test('rejects forged or future note/profile and unbounded request data', () {
    NostrEvent forged(NostrEvent value) => NostrEvent(
          id: value.id,
          pubkey: value.pubkey,
          createdAt: value.createdAt,
          kind: value.kind,
          tags: value.tags,
          content: value.content,
          sig: '0' * 128,
        );
    expect(inspect(target: forged(note)), isNull);
    expect(inspect(recipient: forged(profile)), isNull);
    expect(
        inspect(
            recipient: sign(
                '11', 0, jsonEncode({'lud16': 'alice@zaptest.example.org'}), [],
                createdAt: 1700000100 + 61)),
        isNull);
    final manyTags = [
      ['p', note.pubkey],
      ['e', note.id],
      ['amount', '21000'],
      ...List.generate(126, (_) => ['x', 'y']),
    ];
    expect(inspect(zap: requestWith(manyTags)), isNull);
    final longField = [
      ['p', note.pubkey],
      ['e', note.id],
      ['amount', '21000'],
      ['x', 'x' * 2049],
    ];
    expect(inspect(zap: requestWith(longField)), isNull);
  });

  test('rejects split note and snapshots mutable request tags', () {
    final splitNote = sign('11', 1, 'split', [
      ['zap', '33' * 32]
    ]);
    final splitRequest = requestWith([
      ['p', splitNote.pubkey],
      ['e', splitNote.id],
      ['amount', '21000']
    ]);
    expect(inspect(target: splitNote, zap: splitRequest), isNull);
    final mutable = requestWith(request.tags.map((tag) => [...tag]).toList());
    final result = inspect(zap: mutable)!;
    final snapshot = result.exactRequestJson;
    mutable.tags.first[1] = '00' * 32;
    expect(result.exactRequestJson, snapshot);
    expect(inspect(zap: mutable), isNull);
  });
}
