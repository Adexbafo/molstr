import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/relay_health.dart';
import 'package:molstr/core/nostr/relay_health_session.dart';

class _Route extends TorProxyService {
  _Route(SharedPreferences preferences) : super(preferences: preferences);
  int generation = 0;
  bool installed = true;
  final listeners = <VoidCallback>{};
  @override
  bool get isInstalled => installed;
  @override
  int get routingGeneration => generation;
  @override
  void addRoutingListener(VoidCallback callback) => listeners.add(callback);
  @override
  void removeRoutingListener(VoidCallback callback) =>
      listeners.remove(callback);
  void change() {
    generation++;
    for (final callback in listeners.toList()) {
      callback();
    }
  }
}

class _Health extends RelayHealthService {
  final requests = <List<String>>[];
  final pending = <Completer<List<RelayHealth>>>[];
  @override
  Future<List<RelayHealth>> measureAll(List<String> relays) {
    requests.add(List.of(relays));
    final next = Completer<List<RelayHealth>>();
    pending.add(next);
    return next.future;
  }

  @override
  Future<RelayHealth> measure(String relay) async =>
      (await measureAll([relay])).single;
  void finish(int i) => pending[i].complete([
        for (final relay in requests[i])
          RelayHealth(relay: relay, ok: true, latencyMs: 12),
      ]);
}

void main() {
  late List<String> relays;
  late _Route route;
  late _Health health;
  late RelayHealthSession session;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    route = _Route(await SharedPreferences.getInstance());
    relays = ['wss://a.example', 'wss://b.example'];
    health = _Health();
    session = RelayHealthSession(
        currentRelays: () => relays,
        currentRouting: () => route,
        service: health);
  });
  tearDown(() {
    session.dispose();
    expect(route.listeners, isEmpty);
  });

  test('construction is inert; one explicit check updates sorted observations',
      () async {
    expect(health.requests, isEmpty);
    final pending = session.measure();
    expect(session.busy, isTrue);
    health.finish(0);
    await pending;
    expect(session.results!.length, 2);
    expect(session.busy, isFalse);
  });
  test('all and single-relay entry points share one in-flight capacity',
      () async {
    final first = session.measure();
    expect(await session.measure(relay: relays.first), isNull);
    expect(await session.measure(), isNull);
    expect(health.requests.length, 1);
    health.finish(0);
    await first;
  });
  test('in-place relay edit discards late result without requiring a rebuild',
      () async {
    final pending = session.measure();
    relays.removeAt(0);
    health.finish(0);
    await pending;
    expect(session.results, isNull);
    expect(session.busy, isFalse);
  });
  test(
      'context refresh clears old results and fences older single-relay completion',
      () async {
    final first = session.measure();
    health.finish(0);
    await first;
    final pending = session.measure(relay: relays.first);
    relays = ['wss://replacement.example'];
    session.refreshContext();
    expect(session.results, isNull);
    health.finish(1);
    await pending;
    expect(session.results, isNull);
  });
  test(
      'route change clears observations and holds capacity until late error settles',
      () async {
    final pending = session.measure();
    route.change();
    expect(session.results, isNull);
    expect(await session.measure(), isNull);
    health.pending[0].completeError(StateError('Cancelled old route'));
    await pending;
    expect(session.message, isNull);
    expect(session.busy, isFalse);
    final fresh = session.measure();
    health.finish(1);
    await fresh;
    expect(session.results!.length, 2);
    route.change();
    expect(session.results, isNull);
  });
  test(
      'route object replacement detaches the prior listener and rejects its result',
      () async {
    final old = route;
    final pending = session.measure();
    route = _Route(await SharedPreferences.getInstance());
    session.refreshContext();
    expect(old.listeners, isEmpty);
    health.finish(0);
    await pending;
    expect(session.results, isNull);
  });
  test('queued whole-list consent cannot check a replacement scope', () async {
    final revision = session.revision;
    relays = ['wss://replacement.example'];
    expect(await session.measure(expectedRevision: revision), isNull);
    expect(health.requests, isEmpty);
  });
  test('removed relay cannot be checked by a queued callback', () async {
    relays.removeAt(0);
    expect(await session.measure(relay: 'wss://a.example'), isNull);
    expect(health.requests, isEmpty);
  });
  test('lost routing installation rejects checks and invalidates reads',
      () async {
    final pending = session.measure();
    health.finish(0);
    await pending;
    route.installed = false;
    expect(session.results, isNull);
    expect(await session.measure(), isNull);
    expect(health.requests.length, 1);
  });
  test('incomplete service result does not become a zero-reachable assertion',
      () async {
    final pending = session.measure();
    health.pending[0].complete([]);
    await pending;
    expect(session.results, isNull);
    expect(session.message, contains('unavailable'));
    expect(session.busy, isFalse);
  });
  test(
      'single-relay refresh preserves other observations only in the same scope',
      () async {
    final first = session.measure();
    health.finish(0);
    await first;
    final next = session.measure(relay: relays.first);
    health.finish(1);
    await next;
    expect(session.results!.length, 2);
  });
  test('disposed session ignores a late completion and releases its listener',
      () async {
    final pending = session.measure();
    session.dispose();
    health.finish(0);
    await pending;
    expect(session.results, isNull);
    expect(route.listeners, isEmpty);
    // The fixture tearDown also disposes: use a fresh inert instance there.
    session = RelayHealthSession(
        currentRelays: () => relays,
        currentRouting: () => route,
        service: health);
  });
}
