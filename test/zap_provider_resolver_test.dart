import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';

class FakeOperation implements ZapProviderLookupOperation {
  final completer = Completer<ZapProviderLookupResponse>();
  bool cancelled = false;
  @override
  Future<ZapProviderLookupResponse> get result => completer.future;
  @override
  void cancel() {
    cancelled = true;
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
    final op = FakeOperation();
    operations.add(op);
    return op;
  }
}

const provider =
    'abababababababababababababababababababababababababababababababab';
ZapProviderLookupResponse response(
        {String key = provider, bool allows = true, int status = 200}) =>
    ZapProviderLookupResponse(
        statusCode: status,
        body: jsonEncode({'allowsNostr': allows, 'nostrPubkey': key}));

NostrEvent profile(String address,
        {String key = '11', int created = 1700000000}) =>
    NostrEvent.sign(
        privateKeyHex: key * 32,
        kind: 0,
        content: jsonEncode({'lud16': address}),
        createdAt: created);

void main() {
  test('accepts only a signed recipient profile and derives an HTTPS address',
      () async {
    final lookup = FakeLookup();
    final resolver =
        ZapProviderResolver(lookup: lookup, routingGeneration: () => 0);
    final valid = profile('alice+tip@EXAMPLE.COM');
    final pending =
        resolver.resolve(profile: valid, recipientPubkey: valid.pubkey);
    expect(lookup.urls.single.toString(),
        'https://example.com/.well-known/lnurlp/alice+tip');
    lookup.operations.single.completer
        .complete(response(key: provider.toUpperCase()));
    expect(await pending, provider);
    expect(await resolver.resolve(profile: valid, recipientPubkey: '11' * 32),
        isNull);
    final forged = NostrEvent(
        id: valid.id,
        pubkey: valid.pubkey,
        createdAt: valid.createdAt,
        kind: valid.kind,
        tags: valid.tags,
        content: '{"lud16":"alice@evil.com"}',
        sig: valid.sig);
    expect(
        await resolver.resolve(profile: forged, recipientPubkey: forged.pubkey),
        isNull);
    expect(lookup.urls.length, 1);
  });

  test('rejects unsafe address syntax without making a lookup', () async {
    final lookup = FakeLookup();
    final resolver =
        ZapProviderResolver(lookup: lookup, routingGeneration: () => 0);
    for (final address in [
      'alice@localhost',
      'alice@127.0.0.1',
      'alice@host.local',
      'alice@host.internal',
      'alice@host.onion',
      'alice@host.home.arpa',
      'alice@home.arpa',
      'alice@domain.example',
      'alice@domain.test',
      'alice@domain.invalid',
      'alice@domain.com:443',
      'alice/domain@domain.com',
      '../x@domain.com',
      '..@domain.com',
      'alice@evil.com@domain.com',
      'alice@domain..com',
      'alice@-host.com',
      'alice@host-.com',
      'a b@domain.com',
    ]) {
      final event = profile(address);
      expect(
          await resolver.resolve(profile: event, recipientPubkey: event.pubkey),
          isNull,
          reason: address);
    }
    expect(lookup.urls, isEmpty);
  });

  test('coalesces requests, caches success, and expires by profile id',
      () async {
    final lookup = FakeLookup();
    var clock = DateTime.utc(2026, 1, 1);
    final resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => 0, clock: () => clock);
    final first = profile('alice@example.com');
    final a = resolver.resolve(profile: first, recipientPubkey: first.pubkey);
    final b = resolver.resolve(profile: first, recipientPubkey: first.pubkey);
    expect(lookup.operations.length, 1);
    lookup.operations.last.completer.complete(response());
    expect(await a, provider);
    expect(await b, provider);
    expect(
        await resolver.resolve(profile: first, recipientPubkey: first.pubkey),
        provider);
    final changed = profile('alice@example.com', created: 1700000001);
    final c =
        resolver.resolve(profile: changed, recipientPubkey: changed.pubkey);
    expect(lookup.operations.length, 2);
    lookup.operations.last.completer.complete(response());
    expect(await c, provider);
    clock = clock.add(const Duration(minutes: 11));
    final d = resolver.resolve(profile: first, recipientPubkey: first.pubkey);
    expect(lookup.operations.length, 3);
    lookup.operations.last.completer.complete(response());
    expect(await d, provider);
  });

  test('resolution freshness uses the original deadline, clock and routing',
      () async {
    final lookup = FakeLookup();
    var clock = DateTime.utc(2026);
    var tick = Duration.zero;
    var generation = 0;
    final resolver = ZapProviderResolver(
      lookup: lookup,
      routingGeneration: () => generation,
      clock: () => clock,
      monotonicClock: () => tick,
      successTtl: const Duration(minutes: 10),
    );
    final event = profile('alice@example.com');
    Future<ZapProviderResolution?> get() => resolver.resolveWithValidity(
        profile: event, recipientPubkey: event.pubkey);
    final a = get();
    final b = get();
    expect(lookup.operations, hasLength(1));
    lookup.operations.single.completer.complete(response());
    final first = (await a)!;
    final concurrent = (await b)!;
    expect(first.key, provider);
    expect(
        first.expiresAt, DateTime.utc(2026).add(const Duration(minutes: 10)));
    expect(concurrent.expiresAt, first.expiresAt);
    expect(resolver.isCurrent(first), isTrue);
    clock = clock.add(const Duration(minutes: 9));
    tick += const Duration(minutes: 9);
    final hit = (await get())!;
    expect(hit.expiresAt, first.expiresAt);
    expect(resolver.isCurrent(hit), isTrue);
    // Wall clock may move backwards within its original validity window. The
    // monotonic lifetime must still reject it at the original deadline.
    clock = clock.subtract(const Duration(minutes: 8));
    tick += const Duration(minutes: 1);
    expect(resolver.isCurrent(hit), isFalse);
    final next = get();
    expect(lookup.operations, hasLength(2));
    lookup.operations.last.completer.complete(response());
    final renewed = (await next)!;
    expect(resolver.isCurrent(first), isFalse);
    expect(resolver.isCurrent(renewed), isTrue);
    generation++;
    expect(resolver.isCurrent(renewed), isFalse);
  });

  test('resolution fails closed on rollback, eviction and another resolver',
      () async {
    final lookup = FakeLookup();
    var clock = DateTime.utc(2026);
    var tick = Duration.zero;
    final resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => 0,
        clock: () => clock,
        monotonicClock: () => tick,
        maxCacheEntries: 1);
    final otherResolver = ZapProviderResolver(
        lookup: FakeLookup(),
        routingGeneration: () => 0,
        clock: () => clock,
        monotonicClock: () => tick);
    final firstProfile = profile('alice@example.com');
    Future<ZapProviderResolution> get(NostrEvent p) async {
      final pending =
          resolver.resolveWithValidity(profile: p, recipientPubkey: p.pubkey);
      lookup.operations.last.completer.complete(response());
      return (await pending)!;
    }

    final first = await get(firstProfile);
    expect(otherResolver.isCurrent(first), isFalse);
    clock = clock.subtract(const Duration(seconds: 1));
    expect(resolver.isCurrent(first), isFalse);
    clock = DateTime.utc(2026);
    tick = const Duration(seconds: -1);
    expect(resolver.isCurrent(first), isFalse);
    tick = Duration.zero;
    expect(resolver.isCurrent(first), isTrue);
    final second = await get(profile('bob@example.com', key: '22'));
    expect(resolver.isCurrent(first), isFalse);
    expect(resolver.isCurrent(second), isTrue);
  });

  test('failure, invalid payloads and redirects are negatively cached',
      () async {
    final lookup = FakeLookup();
    var clock = DateTime.utc(2026);
    final resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => 0, clock: () => clock);
    final event = profile('alice@example.com');
    for (final answer in [
      response(status: 302),
      response(allows: false),
      response(key: 'x' * 64),
      const ZapProviderLookupResponse(statusCode: 200, body: 'x'),
      ZapProviderLookupResponse(statusCode: 200, body: 'x' * 16385)
    ]) {
      final pending =
          resolver.resolve(profile: event, recipientPubkey: event.pubkey);
      lookup.operations.last.completer.complete(answer);
      expect(await pending, isNull);
      final count = lookup.operations.length;
      expect(
          await resolver.resolve(profile: event, recipientPubkey: event.pubkey),
          isNull);
      expect(lookup.operations.length, count);
      clock = clock.add(const Duration(seconds: 31));
    }
  });

  test('routing changes invalidate in-flight and cached answers', () async {
    final lookup = FakeLookup();
    var generation = 0;
    final resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => generation);
    final event = profile('alice@example.com');
    final first =
        resolver.resolve(profile: event, recipientPubkey: event.pubkey);
    generation++;
    lookup.operations.first.completer.complete(response());
    expect(await first, isNull);
    final second =
        resolver.resolve(profile: event, recipientPubkey: event.pubkey);
    expect(lookup.operations.length, 2);
    lookup.operations.last.completer.complete(response());
    expect(await second, provider);
    generation++;
    final third =
        resolver.resolve(profile: event, recipientPubkey: event.pubkey);
    expect(lookup.operations.length, 3);
    lookup.operations.last.completer.complete(response());
    expect(await third, provider);
  });

  test('caps concurrent work and cancels timed-out operations', () async {
    final lookup = FakeLookup();
    final resolver = ZapProviderResolver(
        lookup: lookup,
        routingGeneration: () => 0,
        maxConcurrent: 1,
        timeout: const Duration(milliseconds: 30));
    final first = profile('alice@example.com');
    final second = profile('bob@example.com', key: '22');
    final pending =
        resolver.resolve(profile: first, recipientPubkey: first.pubkey);
    expect(
        await resolver.resolve(profile: second, recipientPubkey: second.pubkey),
        isNull);
    expect(lookup.operations.length, 1);
    expect(await pending, isNull);
    expect(lookup.operations.first.cancelled, isTrue);
    await Future<void>.delayed(Duration.zero);
    final next =
        resolver.resolve(profile: second, recipientPubkey: second.pubkey);
    expect(lookup.operations.length, 2);
    lookup.operations.last.completer.complete(response());
    expect(await next, provider);
  });

  test('timeout cannot be replaced by a late successful response', () async {
    final lookup = HangingLookup();
    var clock = DateTime.utc(2026);
    final resolver = ZapProviderResolver(
      lookup: lookup,
      routingGeneration: () => 0,
      maxConcurrent: 1,
      timeout: const Duration(milliseconds: 20),
      clock: () => clock,
    );
    final first = profile('alice@example.com');
    final second = profile('bob@example.com', key: '22');
    final pending =
        resolver.resolve(profile: first, recipientPubkey: first.pubkey);
    expect(await pending, isNull);
    expect(lookup.operation.cancelled, isTrue);
    clock = clock.add(const Duration(minutes: 1));
    // A failed cancellation cannot permit an unbounded number of new requests.
    expect(
        await resolver.resolve(profile: second, recipientPubkey: second.pubkey),
        isNull);
    lookup.operation.completer.complete(response());
    await Future<void>.delayed(Duration.zero);
    // The late result must not overwrite the failed lookup's cache entry.
    final retry =
        resolver.resolve(profile: first, recipientPubkey: first.pubkey);
    expect(lookup.starts, 2);
    lookup.next.completer.complete(response());
    expect(await retry, provider);
  });

  test('evicts oldest cache entries within a bounded cache', () async {
    final lookup = FakeLookup();
    final resolver = ZapProviderResolver(
        lookup: lookup, routingGeneration: () => 0, maxCacheEntries: 1);
    final first = profile('alice@example.com');
    final second = profile('bob@example.com', key: '22');
    for (final event in [first, second, first]) {
      final pending =
          resolver.resolve(profile: event, recipientPubkey: event.pubkey);
      lookup.operations.last.completer.complete(response());
      expect(await pending, provider);
    }
    expect(lookup.operations.length, 3);
  });

  test(
      'outgoing resolution binds vetted cross-host callback, limits and coalesced cache',
      () async {
    final lookup = FakeLookup();
    var generation = 0;
    var clock = DateTime.utc(2026);
    var tick = Duration.zero;
    final resolver = ZapProviderResolver(
      lookup: lookup,
      routingGeneration: () => generation,
      clock: () => clock,
      monotonicClock: () => tick,
      successTtl: const Duration(minutes: 10),
    );
    final recipient = profile('alice@example.com');
    final incomingFuture = resolver.resolveWithValidity(
      profile: recipient,
      recipientPubkey: recipient.pubkey,
    );
    final outgoingFuture = resolver.resolveOutgoingWithValidity(
      profile: recipient,
      recipientPubkey: recipient.pubkey,
    );
    expect(lookup.operations, hasLength(1));
    lookup.operations.single.completer.complete(
      ZapProviderLookupResponse(
        statusCode: 200,
        body: jsonEncode({
          'callback': 'https://callback.example.net/lnurlp/alice/pay?tenant=1',
          'minSendable': 1000,
          'maxSendable': 5000000,
          'metadata': '[]',
          'allowsNostr': true,
          'nostrPubkey': provider.toUpperCase(),
        }),
      ),
    );
    final incoming = (await incomingFuture)!;
    final outgoing = (await outgoingFuture)!;
    expect(incoming.key, provider);
    expect(outgoing.providerPubkey, provider);
    expect(outgoing.recipientPubkey, recipient.pubkey);
    expect(outgoing.profileId, recipient.id);
    expect(
      outgoing.providerUri.toString(),
      'https://example.com/.well-known/lnurlp/alice',
    );
    expect(
      outgoing.callbackUri.toString(),
      'https://callback.example.net/lnurlp/alice/pay?tenant=1',
    );
    expect(outgoing.minSendableMsats, 1000);
    expect(outgoing.maxSendableMsats, 5000000);
    expect(outgoing.allowsAmountMsats(999), isFalse);
    expect(outgoing.allowsAmountMsats(1000), isTrue);
    expect(outgoing.allowsAmountMsats(5000000), isTrue);
    expect(outgoing.allowsAmountMsats(5000001), isFalse);
    expect(resolver.isOutgoingCurrent(outgoing), isTrue);

    clock = clock.add(const Duration(minutes: 5));
    tick += const Duration(minutes: 5);
    final cached = (await resolver.resolveOutgoingWithValidityOffThread(
      profile: recipient,
      recipientPubkey: recipient.pubkey,
      isStillAllowed: () => true,
    ))!;
    expect(lookup.operations, hasLength(1));
    expect(cached.expiresAt, outgoing.expiresAt);
    expect(resolver.isOutgoingCurrent(cached), isTrue);

    generation++;
    expect(resolver.isOutgoingCurrent(cached), isFalse);
  });

  test('outgoing resolution fails closed on missing or unsafe callback/limits',
      () async {
    final lookup = FakeLookup();
    var generation = 0;
    final resolver = ZapProviderResolver(
      lookup: lookup,
      routingGeneration: () => generation,
    );
    final recipient = profile('alice@example.com');
    final invalidBodies = <Map<String, Object?>>[
      {'allowsNostr': true, 'nostrPubkey': provider},
      {
        'callback': 'http://callback.example.net/cb',
        'minSendable': 1000,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
      {
        'callback': 'https://127.0.0.1/cb',
        'minSendable': 1000,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
      {
        'callback': 'https://callback.local/cb',
        'minSendable': 1000,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
      {
        'callback': 'https://callback.onion/cb',
        'minSendable': 1000,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
      {
        'callback': 'https://callback.example.net/cb?amount=1000',
        'minSendable': 1000,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
      {
        'callback': ' https://callback.example.net/cb ',
        'minSendable': 1000,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
      {
        'callback': 'https://callback.example.net/cb',
        'minSendable': 1000.5,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
      {
        'callback': 'https://callback.example.net/cb',
        'minSendable': 3000,
        'maxSendable': 2000,
        'metadata': '[]',
        'allowsNostr': true,
        'nostrPubkey': provider,
      },
    ];
    for (final body in invalidBodies) {
      generation++;
      final pending = resolver.resolveOutgoingWithValidity(
        profile: recipient,
        recipientPubkey: recipient.pubkey,
      );
      lookup.operations.last.completer.complete(
        ZapProviderLookupResponse(statusCode: 200, body: jsonEncode(body)),
      );
      expect(await pending, isNull, reason: jsonEncode(body));
    }
  });
}

class HangingOperation implements ZapProviderLookupOperation {
  final completer = Completer<ZapProviderLookupResponse>();
  bool cancelled = false;
  @override
  Future<ZapProviderLookupResponse> get result => completer.future;
  @override
  void cancel() => cancelled = true;
}

class HangingLookup implements ZapProviderLookup {
  final operation = HangingOperation();
  final next = HangingOperation();
  int starts = 0;
  @override
  ZapProviderLookupOperation start(Uri url) => starts++ == 0 ? operation : next;
}
