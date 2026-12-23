import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/core/payments/zap_receipt_session.dart';
import 'package:molstr/core/payments/zap_relay_adapter.dart';
import 'package:molstr/core/payments/zap_relay_collection.dart';

class _Route extends TorProxyService {
  _Route(SharedPreferences preferences) : super(preferences: preferences);
  int generation = 0;
  final listeners = <VoidCallback>{};
  @override
  bool get isInstalled => true;
  @override
  int get routingGeneration => generation;
  @override
  void addRoutingListener(VoidCallback listener) => listeners.add(listener);
  @override
  void removeRoutingListener(VoidCallback listener) =>
      listeners.remove(listener);
  void change() {
    generation++;
    for (final listener in listeners.toList()) {
      listener();
    }
  }
}

class _Adapter extends ZapRelayAdapter {
  _Adapter(super.routing, this.snapshot);
  Future<ZapRelaySnapshot?> snapshot;
  int calls = 0, cancels = 0;
  @override
  void cancel() {
    cancels++;
  }

  @override
  Future<ZapRelaySnapshot?> collect({
    required Set<Uri> configuredRelays,
    required Set<String> authors,
    required Set<String> targetIds,
    Iterable<NostrEvent> previousProfiles = const [],
    Set<String> previouslyBlocked = const {},
    Duration timeout = const Duration(seconds: 5),
  }) {
    calls++;
    return snapshot;
  }
}

class _Operation implements ZapProviderLookupOperation {
  _Operation(String provider)
      : result = Future.value(ZapProviderLookupResponse(
          statusCode: 200,
          body: jsonEncode({'allowsNostr': true, 'nostrPubkey': provider}),
        ));
  @override
  final Future<ZapProviderLookupResponse> result;
  @override
  void cancel() {}
}

class _Lookup implements ZapProviderLookup {
  _Lookup(this.provider);
  String provider;
  int calls = 0;
  @override
  ZapProviderLookupOperation start(Uri url) {
    calls++;
    expect(url.host, 'zaptest.example.org');
    return _Operation(provider);
  }
}

void main() {
  final target = NostrEvent.fromJsonVerified(jsonDecode(
          File('test/fixtures/zap_validation/target.json').readAsStringSync())
      as Map<String, dynamic>)!;
  final profile = NostrEvent.sign(
      privateKeyHex: '11' * 32,
      kind: 0,
      content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
      tags: [],
      createdAt: 1700000000);
  final receipt = NostrEvent.sign(
      privateKeyHex: '33' * 32,
      kind: 9735,
      content: '',
      createdAt: 1700000100,
      tags: [
        ['p', target.pubkey],
        ['e', target.id],
        [
          'description',
          File('test/fixtures/zap_validation/request.json').readAsStringSync()
        ],
        [
          'bolt11',
          File('test/fixtures/zap_validation/invoice.txt')
              .readAsStringSync()
              .trim()
        ],
        ['preimage', '55' * 32],
      ]);
  late _Route route;
  late _Adapter adapter;
  late _Lookup lookup;
  final sessions = <ZapReceiptSession>[];
  Future<ZapRelaySnapshot?> snapshot() async {
    final collection = ZapRelayCollection(
        relayIds: {'wss://relay.example'},
        authors: {target.pubkey},
        targetIds: {target.id},
        routingGeneration: () => route.routingGeneration);
    collection.add('wss://relay.example', profile);
    collection.add('wss://relay.example', receipt);
    collection.add('wss://relay.example', receipt);
    collection.endOfStoredEvents('wss://relay.example');
    return collection.finish();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    route = _Route(await SharedPreferences.getInstance());
    lookup = _Lookup(receipt.pubkey);
    adapter = _Adapter(route, snapshot());
  });
  tearDown(() {
    for (final session in sessions) {
      session.dispose();
    }
    sessions.clear();
    expect(route.listeners, isEmpty);
  });
  ZapReceiptSession make(
      {_Adapter? transport, bool Function()? contextCurrent}) {
    final session = ZapReceiptSession(
        target: target,
        routing: route,
        adapterOverride: transport ?? adapter,
        lookupOverride: lookup,
        isContextCurrent: contextCurrent);
    sessions.add(session);
    return session;
  }

  test(
      'construction does no I/O; explicit verification deduplicates and refresh replaces',
      () async {
    final session = make();
    expect(adapter.calls, 0);
    expect(lookup.calls, 0);
    expect(session.aggregate, isNull);
    await session.verify(['wss://relay.example']);
    expect(session.aggregate?.msatsByTarget[target.id], 21000);
    expect(session.aggregate?.ignoredDuplicates, 1);
    expect(lookup.calls, 1);
    await session.verify(['wss://relay.example']);
    expect(session.aggregate?.msatsByTarget[target.id], 21000);
    route.change();
    expect(session.aggregate, isNull);
  });
  test('wrong provider key never creates a badge or zero count', () async {
    lookup.provider = 'ab' * 32;
    final session = make();
    await session.verify(['wss://relay.example']);
    expect(session.aggregate, isNull);
  });
  test(
      'cancelled collection cannot resurrect authority and shared capacity stays held',
      () async {
    final held = Completer<ZapRelaySnapshot?>();
    adapter.snapshot = held.future;
    final first = make();
    final secondAdapter = _Adapter(route, snapshot());
    final second = make(transport: secondAdapter);
    final pending = first.verify(['wss://relay.example']);
    first.cancelCurrent();
    await second.verify(['wss://relay.example']);
    expect(secondAdapter.calls, 0);
    held.complete(await snapshot());
    await pending;
    expect(first.aggregate, isNull);
    expect(lookup.calls, 0);
    await second.verify(['wss://relay.example']);
    expect(second.aggregate?.msatsByTarget[target.id], 21000);
  });
  test(
      'late collection error preserves cancellation and releases shared capacity',
      () async {
    final held = Completer<ZapRelaySnapshot?>();
    adapter.snapshot = held.future;
    final session = make();
    final pending = session.verify(['wss://relay.example']);
    session.cancelCurrent();
    final message = session.message;
    held.completeError(StateError('late collection failure'));
    await pending;
    expect(session.message, message);
    expect(session.aggregate, isNull);
    expect(session.busy, isFalse);
    final second = make(transport: _Adapter(route, snapshot()));
    await second.verify(['wss://relay.example']);
    expect(second.aggregate, isNotNull);
  });

  test(
      'stale receipt consent stops before collection and before provider lookup',
      () async {
    var current = false;
    final session = make(contextCurrent: () => current);
    await session.verify(['wss://relay.example']);
    expect(adapter.calls, 0);
    current = true;
    final held = Completer<ZapRelaySnapshot?>();
    adapter.snapshot = held.future;
    final pending = session.verify(['wss://relay.example']);
    current = false;
    held.complete(await snapshot());
    await pending;
    expect(lookup.calls, 0);
    expect(session.aggregate, isNull);
  });

  test('scope is checked on every evidence read, including callback failure',
      () async {
    var current = true;
    var broken = false;
    final session = make(contextCurrent: () {
      if (broken) throw StateError('scope unavailable');
      return current;
    });
    await session.verify(['wss://relay.example']);
    expect(session.aggregate, isNotNull);
    current = false;
    expect(session.aggregate, isNull);
    current = true;
    broken = true;
    expect(session.aggregate, isNull);
  });

  test('invalid or excessive configured relays fail before collection',
      () async {
    final session = make();
    await session.verify(['file:///etc/passwd']);
    expect(adapter.calls, 0);
    await session.verify(List.filled(9, 'wss://relay.example'));
    expect(adapter.calls, 0);
    expect(session.aggregate, isNull);
  });
}
