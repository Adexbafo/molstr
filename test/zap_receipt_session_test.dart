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
  bool installed = true;
  @override
  bool get isInstalled => installed;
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

class _HeldOperation implements ZapProviderLookupOperation {
  final response = Completer<ZapProviderLookupResponse>();
  int cancellations = 0;
  @override
  Future<ZapProviderLookupResponse> get result => response.future;
  @override
  void cancel() {
    cancellations++;
  } // Deliberately does not settle yet.
}

class _HeldLookup extends _Lookup {
  _HeldLookup(super.provider);
  final operation = _HeldOperation();
  @override
  ZapProviderLookupOperation start(Uri url) {
    calls++;
    expect(url.host, 'zaptest.example.org');
    return operation;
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
      {_Adapter? transport,
      _Lookup? providerLookup,
      bool Function()? contextCurrent}) {
    final session = ZapReceiptSession(
        target: target,
        routing: route,
        adapterOverride: transport ?? adapter,
        lookupOverride: providerLookup ?? lookup,
        isContextCurrent: contextCurrent);
    sessions.add(session);
    return session;
  }

  for (final failure in [
    'context',
    'context exception',
    'route installation'
  ]) {
    test('scope failure is irreversible until explicit verification: $failure',
        () async {
      var current = true;
      var broken = false;
      final session = make(contextCurrent: () {
        if (broken) throw StateError('scope unavailable');
        return current;
      });
      await session.verify(['wss://relay.example']);
      expect(session.aggregate, isNotNull);
      if (failure == 'context') current = false;
      if (failure == 'context exception') broken = true;
      if (failure == 'route installation') route.installed = false;
      expect(session.aggregate, isNull);
      expect(session.observedAt, isNull);
      current = true;
      broken = false;
      route.installed = true;
      // Restoring a getter/override is not fresh user consent.
      expect(session.aggregate, isNull);
      expect(adapter.calls, 1);
      await session.verify(['wss://relay.example']);
      expect(session.aggregate, isNotNull);
      expect(adapter.calls, 2);
    });
  }

  for (final failure in ['context', 'route installation']) {
    test(
        'observed $failure loss during collection cannot be undone by restoration',
        () async {
      var current = true;
      final held = Completer<ZapRelaySnapshot?>();
      adapter.snapshot = held.future;
      final session = make(contextCurrent: () => current);
      final pending = session.verify(['wss://relay.example']);
      if (failure == 'context') current = false;
      if (failure == 'route installation') route.installed = false;
      expect(session.aggregate, isNull); // Observe/revoke the old consent.
      current = true;
      route.installed = true;
      held.complete(await snapshot());
      await pending;
      expect(lookup.calls, 0);
      expect(session.aggregate, isNull);
    });
  }

  test('lost route installation after collection prevents provider lookup',
      () async {
    final held = Completer<ZapRelaySnapshot?>();
    adapter.snapshot = held.future;
    final session = make();
    final pending = session.verify(['wss://relay.example']);
    route.installed = false; // No routing-generation event was delivered.
    held.complete(await snapshot());
    await pending;
    expect(lookup.calls, 0);
    expect(session.aggregate, isNull);
  });

  test('logical provider timeout cannot admit a second session', () async {
    final held = _HeldLookup(receipt.pubkey);
    final first = make(providerLookup: held);
    final pending = first.verify(['wss://relay.example']);
    addTearDown(() async {
      if (!held.operation.response.isCompleted) {
        held.operation.response.completeError(StateError('fixture cleanup'));
      }
      await pending;
      await Future<void>.delayed(Duration.zero);
    });
    await pending.timeout(const Duration(seconds: 12));
    expect(held.calls, 1);
    expect(held.operation.cancellations, 1);
    expect(first.aggregate, isNull);
    expect(first.busy, isTrue); // The provider future has not actually settled.
    final nextTransport = _Adapter(route, snapshot());
    final next = make(transport: nextTransport);
    await next.verify(['wss://relay.example']);
    expect(nextTransport.calls, 0);
    held.operation.response
        .completeError(StateError('late provider completion'));
    for (var i = 0; i < 20 && first.busy; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(first.busy, isFalse);
    await next.verify(['wss://relay.example']);
    expect(next.aggregate, isNotNull);
  });

  for (final completion in ['success', 'error']) {
    test(
        'provider cancellation retains shared capacity until late $completion settles',
        () async {
      final held = _HeldLookup(receipt.pubkey);
      final first = make(providerLookup: held);
      final pending = first.verify(['wss://relay.example']);
      addTearDown(() async {
        if (!held.operation.response.isCompleted) {
          held.operation.response.completeError(StateError('fixture cleanup'));
        }
        await pending;
        await Future<void>.delayed(Duration.zero);
      });
      for (var i = 0; i < 300 && held.calls == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(held.calls, 1);
      first.cancelCurrent();
      expect(held.operation.cancellations, 1);
      final cancelledMessage = first.message;
      // The resolver's bounded logical timeout does not prove the underlying
      // operation settled. Dismiss/reopen cannot create another provider slot.
      await pending.timeout(const Duration(seconds: 12));
      expect(first.message, cancelledMessage);
      expect(first.busy, isTrue);
      sessions.remove(first);
      first.dispose();
      final secondTransport = _Adapter(route, snapshot());
      final second = make(transport: secondTransport);
      await second.verify(['wss://relay.example']);
      expect(secondTransport.calls, 0);
      if (completion == 'success') {
        held.operation.response.complete(ZapProviderLookupResponse(
            statusCode: 200,
            body: jsonEncode(
                {'allowsNostr': true, 'nostrPubkey': receipt.pubkey})));
      } else {
        held.operation.response
            .completeError(StateError('late provider failure'));
      }
      for (var i = 0; i < 20 && first.busy; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(first.busy, isFalse);
      expect(first.aggregate, isNull);
      expect(held.operation.cancellations, 1);
      await second.verify(['wss://relay.example']);
      expect(secondTransport.calls, 1);
      expect(second.aggregate, isNotNull);
    });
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
