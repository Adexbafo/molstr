import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_receipt.dart';
import 'package:molstr/core/payments/zap_validation_candidate.dart';

const dir = 'test/fixtures/zap_validation';
String fixture(String name) => File('$dir/$name').readAsStringSync();
NostrEvent eventFromFile(String name) => NostrEvent.fromJsonVerified(
    jsonDecode(fixture(name)) as Map<String, dynamic>)!;

class FakeOperation implements ZapProviderLookupOperation {
  final completer = Completer<ZapProviderLookupResponse>();
  @override
  Future<ZapProviderLookupResponse> get result => completer.future;
  @override
  void cancel() {
    if (!completer.isCompleted) {
      completer.completeError(StateError('cancelled'));
    }
  }
}

class FakeLookup implements ZapProviderLookup {
  final urls = <Uri>[];
  final operations = <FakeOperation>[];
  @override
  ZapProviderLookupOperation start(Uri url) {
    urls.add(url);
    final operation = FakeOperation();
    operations.add(operation);
    return operation;
  }
}

void main() {
  final target = eventFromFile('target.json');
  final request = eventFromFile('request.json');
  final description = fixture('request.json');
  final invoice = fixture('invoice.txt').trim();
  NostrEvent sign(String key, int kind, List<List<String>> tags,
          {String content = '', int created = 1700000100}) =>
      NostrEvent.sign(
          privateKeyHex: key * 32,
          kind: kind,
          tags: tags,
          content: content,
          createdAt: created);
  final provider = sign('33', 0, []).pubkey;
  final profile = sign('11', 0, [],
      content: jsonEncode({'lud16': 'alice@zaptest.example.org'}));
  NostrEvent receipt(
          {String key = '33',
          String? value,
          String? desc,
          int created = 1700000100,
          List<List<String>> extra = const []}) =>
      sign(
          key,
          9735,
          [
            ['p', target.pubkey],
            ['e', target.id],
            ['bolt11', value ?? invoice],
            ['description', desc ?? description],
            ...extra,
          ],
          created: created);
  final fixedNow =
      DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000, isUtc: true);
  var generation = 0;
  var currentProfileId = profile.id;
  late FakeLookup lookup;
  late ZapProviderResolver resolver;

  setUp(() {
    generation = 0;
    currentProfileId = profile.id;
    lookup = FakeLookup();
    resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => generation);
  });

  Future<ZapValidationCandidate?> validate(NostrEvent receiptEvent,
          {NostrEvent? note,
          NostrEvent? userProfile,
          ZapInvoiceNetwork network = ZapInvoiceNetwork.bitcoin}) =>
      inspectZapValidationCandidate(
          receipt: receiptEvent,
          target: note ?? target,
          recipientProfile: userProfile ?? profile,
          resolver: resolver,
          routingGeneration: () => generation,
          isCurrentProfile: (pubkey, id) =>
              pubkey == target.pubkey && id == currentProfileId,
          expectedNetwork: network,
          now: fixedNow);

  void reply({String? key}) =>
      lookup.operations.last.completer.complete(ZapProviderLookupResponse(
          statusCode: 200,
          body: jsonEncode(
              {'allowsNostr': true, 'nostrPubkey': key ?? provider})));

  test('combines signed request, real invoice, preimage, profile and provider',
      () async {
    final r = receipt(extra: [
      ['preimage', '55' * 32],
      ['P', request.pubkey],
      ['k', '1']
    ]);
    final result = validate(r);
    expect(lookup.urls.single.toString(),
        'https://zaptest.example.org/.well-known/lnurlp/alice');
    reply();
    final candidate = await result;
    expect(candidate, isNotNull);
    expect(candidate!.receiptId, r.id);
    expect(candidate.targetId, target.id);
    expect(candidate.recipientPubkey, target.pubkey);
    expect(candidate.senderPubkey, request.pubkey);
    expect(candidate.providerPubkey, provider);
    expect(candidate.amountMsats, 21000);
    expect(candidate.paymentHash,
        '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c');
    expect(candidate.profileId, profile.id);
    expect(validateZapReceipt(r), isNull); // No production behavior is enabled.
    final cached = await validate(r);
    expect(cached, isNotNull);
    expect(lookup.urls, hasLength(1));
  });

  test('candidate carries the provider resolution for point-of-use checks',
      () async {
    var clock = DateTime.utc(2026);
    var tick = Duration.zero;
    final localLookup = FakeLookup();
    final localResolver = ZapProviderResolver(
      lookup: localLookup,
      routingGeneration: () => generation,
      clock: () => clock,
      monotonicClock: () => tick,
      successTtl: const Duration(minutes: 1),
    );
    final pending = inspectZapValidationCandidate(
      receipt: receipt(),
      target: target,
      recipientProfile: profile,
      resolver: localResolver,
      routingGeneration: () => generation,
      isCurrentProfile: (pubkey, id) =>
          pubkey == target.pubkey && id == profile.id,
      expectedNetwork: ZapInvoiceNetwork.bitcoin,
      now: fixedNow,
    );
    localLookup.operations.single.completer.complete(ZapProviderLookupResponse(
      statusCode: 200,
      body: jsonEncode({'allowsNostr': true, 'nostrPubkey': provider}),
    ));
    final candidate = (await pending)!;
    bool current() => candidate.isStillCurrent(
          resolver: localResolver,
          currentRoutingGeneration: () => generation,
          isCurrentProfile: (pubkey, id) =>
              pubkey == target.pubkey && id == currentProfileId,
        );
    expect(current(), isTrue);
    currentProfileId = '00' * 32;
    expect(current(), isFalse);
    currentProfileId = profile.id;
    expect(
        candidate.isStillCurrent(
          resolver: localResolver,
          currentRoutingGeneration: () => generation + 1,
          isCurrentProfile: (_, __) => true,
        ),
        isFalse);
    expect(current(), isTrue);
    expect(candidate.providerResolution.profileId, profile.id);
    clock = clock.add(const Duration(seconds: 30));
    tick += const Duration(minutes: 1);
    expect(current(), isFalse);
  });

  test('validates receipt-time expiry, not current wall-clock expiry',
      () async {
    final pending = validate(receipt());
    reply();
    expect(await pending, isNotNull);
    expect(await validate(receipt(created: 1700003602)), isNull);
    expect(await validate(receipt(created: 1700000002 - 61)), isNull);
    expect(await validate(receipt(created: 1800000061)), isNull);
    expect(lookup.urls, hasLength(1));
  });

  test('fails locally on invalid invoices, commitments, preimages and tags',
      () async {
    final badSig = Nip19.decode(invoice);
    final mutated = List<int>.of(badSig.words);
    mutated[mutated.length - 10] ^= 1;
    final altered = Nip19.encode(badSig.hrp, mutated);
    for (final item in [
      receipt(value: fixture('wrong-amount.txt').trim()),
      receipt(value: fixture('wrong-description.txt').trim()),
      receipt(value: fixture('testnet.txt').trim()),
      receipt(value: altered),
      receipt(desc: '$description '),
      receipt(extra: [
        ['preimage', '00' * 32]
      ]),
      receipt(extra: [
        ['preimage', '55' * 32],
        ['preimage', '55' * 32]
      ]),
      receipt(extra: [
        ['preimage', 'bad']
      ]),
      receipt(extra: [
        ['k', '0']
      ]),
      receipt(extra: [
        ['P', target.pubkey]
      ]),
      receipt(extra: [
        ['p', target.pubkey]
      ]),
      receipt(extra: [
        ['a', '1:2:3']
      ]),
    ]) {
      expect(await validate(item), isNull);
    }
    expect(lookup.urls, isEmpty);
  });

  test('binds receipt to authenticated provider and to recipient profile',
      () async {
    final pending = validate(receipt(key: '55'));
    reply();
    expect(await pending, isNull);
    final otherProfile =
        sign('22', 0, [], content: jsonEncode({'lud16': 'x@evil.com'}));
    expect(await validate(receipt(), userProfile: otherProfile), isNull);
    expect(lookup.urls, hasLength(1));
  });

  test('checks optional request LNURL and provider P against the profile',
      () async {
    for (final name in ['lnurl-valid', 'provider-P-valid']) {
      final pending = validate(receipt(
          value: fixture('$name.txt').trim(), desc: fixture('$name.json')));
      // The second valid case may use the resolver cache.
      if (lookup.operations.isNotEmpty &&
          !lookup.operations.last.completer.isCompleted) {
        reply();
      }
      expect(await pending, isNotNull, reason: name);
    }
    final requestsBefore = lookup.urls.length;
    for (final name in ['lnurl-wrong', 'provider-P-wrong']) {
      expect(
          await validate(receipt(
              value: fixture('$name.txt').trim(), desc: fixture('$name.json'))),
          isNull,
          reason: name);
    }
    expect(lookup.urls.length, requestsBefore);
  });

  test('rejects failed or malformed provider lookups', () async {
    final pending = validate(receipt());
    lookup.operations.single.completer.complete(const ZapProviderLookupResponse(
        statusCode: 200, body: '{"allowsNostr":false}'));
    expect(await pending, isNull);
  });

  test('explicitly requires matching chain', () async {
    final pending = validate(receipt(value: fixture('testnet.txt').trim()),
        network: ZapInvoiceNetwork.testnet);
    reply();
    final c = await pending;
    expect(c?.network, ZapInvoiceNetwork.testnet);
  });

  test('rejects changed routing or profile while provider lookup is pending',
      () async {
    var pending = validate(receipt());
    generation++;
    reply();
    expect(await pending, isNull);
    pending = validate(receipt());
    currentProfileId = '00' * 32;
    reply();
    expect(await pending, isNull);
  });

  test('snapshots mutable event tag lists before awaiting the provider',
      () async {
    final mutable = receipt();
    final pending = validate(mutable);
    mutable.tags.add(['p', 'ff' * 32]);
    reply();
    final c = await pending;
    expect(c, isNotNull);
    expect(c!.receiptId, mutable.id);
    expect(mutable.verify(), isFalse);
  });
}
