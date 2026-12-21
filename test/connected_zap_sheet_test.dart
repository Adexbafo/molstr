import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/ui/payments/connected_zap_sheet.dart';

class _Identity extends IdentityService {
  int reads = 0;
  Completer<Identity?>? pending;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    return pending == null ? null : await pending!.future;
  }
}

class _Relays extends RelayService {
  int queries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    queries++;
    throw const SocketException('no network allowed');
  }
}

class _Routing extends TorProxyService {
  _Routing({required super.preferences});
  final listeners = <VoidCallback>{};
  int generation = 0;
  @override
  int get routingGeneration => generation;
  @override
  bool get isInstalled => true;
  @override
  void addRoutingListener(VoidCallback listener) => listeners.add(listener);
  @override
  void removeRoutingListener(VoidCallback listener) =>
      listeners.remove(listener);
  void changeRoute() {
    generation++;
    for (final listener in List<VoidCallback>.of(listeners)) {
      listener();
    }
  }
}

void main() {
  testWidgets(
      'opening and consenting do not query relays, read keys, initialize or pay',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity();
    final relays = _Relays();
    final routing = TorProxyService(preferences: prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test note',
        createdAt: 1700000000);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectedZapSheet(
                target: target,
                relays: const ['wss://relay.example'],
                identityService: identity,
                relayService: relays,
                routing: routing))));
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    await tester.enterText(find.byType(TextField), '0');
    await tester.ensureVisible(find.text('Review connected-wallet zap'));
    await tester.tap(find.text('Review connected-wallet zap'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a positive whole-satoshi amount.'), findsOneWidget);
    expect(identity.reads, 0);
    expect(relays.queries, 0);
  });
  for (final change in [
    'target',
    'identity',
    'relay-service',
    'routing',
    'relays',
    'in-place-relays'
  ]) {
    testWidgets(
        'connected review retires after $change replacement and rejects queued callbacks',
        (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var identity = _Identity();
      var relays = _Relays();
      var route = _Routing(preferences: prefs);
      final oldRoute = route;
      final oldIdentity = identity;
      final oldRelays = relays;
      var urls = <String>['wss://relay.example'];
      var target = NostrEvent.sign(
          privateKeyHex: '1' * 64,
          kind: 1,
          content: 'first',
          createdAt: 1700000000);
      Future<void> mount() => tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ConnectedZapSheet(
                  target: target,
                  relays: urls,
                  identityService: identity,
                  relayService: relays,
                  routing: route))));
      await mount();
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      final queued =
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
      switch (change) {
        case 'target':
          target = NostrEvent.sign(
              privateKeyHex: '2' * 64,
              kind: 1,
              content: 'replacement',
              createdAt: 1700000001);
        case 'identity':
          identity = _Identity();
        case 'relay-service':
          relays = _Relays();
        case 'routing':
          route = _Routing(preferences: prefs);
        case 'relays':
          urls = ['wss://other.example'];
        case 'in-place-relays':
          urls.add('wss://other.example');
      }
      await mount();
      await tester.pump();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      expect(
          tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
          isFalse);
      expect(find.textContaining('Close and review again'), findsOneWidget);
      queued();
      await tester.pumpAndSettle();
      expect(oldIdentity.reads, 0);
      expect(identity.reads, 0);
      expect(oldRelays.queries, 0);
      expect(relays.queries, 0);
      if (change == 'routing') {
        expect(oldRoute.listeners, isEmpty);
        expect(route.listeners, hasLength(1));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(oldRoute.listeners, isEmpty);
      expect(route.listeners, isEmpty);
      oldRoute.changeRoute();
      route.changeRoute();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'connected route change retires consent even when route generation changes back',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity();
    final relays = _Relays();
    final route = _Routing(preferences: prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test',
        createdAt: 1700000000);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectedZapSheet(
                target: target,
                relays: const ['wss://relay.example'],
                identityService: identity,
                relayService: relays,
                routing: route))));
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    final queued =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    route.changeRoute();
    route.generation = 0;
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse);
    queued();
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(route.listeners, isEmpty);
  });

  testWidgets(
      'connected pending identity read cannot advance into a replacement context',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity()..pending = Completer<Identity?>();
    final replacement = _Identity();
    final relays = _Relays();
    final route = _Routing(preferences: prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test',
        createdAt: 1700000000);
    Future<void> mount(IdentityService service) =>
        tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ConnectedZapSheet(
                    target: target,
                    relays: const ['wss://relay.example'],
                    identityService: service,
                    relayService: relays,
                    routing: route))));
    await mount(identity);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.ensureVisible(find.text('Review connected-wallet zap'));
    await tester.tap(find.text('Review connected-wallet zap'));
    await tester.pump();
    expect(identity.reads, 1);
    await mount(replacement);
    identity.pending!
        .complete(Identity(pubkey: target.pubkey, npub: 'test-only'));
    await tester.pumpAndSettle();
    expect(replacement.reads, 0);
    expect(relays.queries, 0);
    expect(find.textContaining('Close and review again'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'connected same-context parent rebuild preserves unsubmitted consent without work',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity();
    final relays = _Relays();
    final route = _Routing(preferences: prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test',
        createdAt: 1700000000);
    Future<void> mount() => tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectedZapSheet(
                target: target,
                relays: List.of(['wss://relay.example']),
                identityService: identity,
                relayService: relays,
                routing: route))));
    await mount();
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await mount();
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'connected shared relays mutated without rebuild reject queued action before key reads',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity();
    final relays = _Relays();
    final route = _Routing(preferences: prefs);
    final urls = ['wss://relay.example'];
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test',
        createdAt: 1700000000);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectedZapSheet(
                target: target,
                relays: urls,
                identityService: identity,
                relayService: relays,
                routing: route))));
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    final queued =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    urls.add('wss://other.example');
    queued();
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    urls.removeLast();
    queued();
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('connected identity replacement and return cannot rearm consent',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity();
    final replacement = _Identity();
    final relays = _Relays();
    final route = _Routing(preferences: prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test',
        createdAt: 1700000000);
    Future<void> mount(IdentityService service) =>
        tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ConnectedZapSheet(
                    target: target,
                    relays: const ['wss://relay.example'],
                    identityService: service,
                    relayService: relays,
                    routing: route))));
    await mount(identity);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    final queued =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    await mount(replacement);
    await mount(identity);
    queued();
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(
        tester
            .widget<CheckboxListTile>(find.byType(CheckboxListTile))
            .onChanged,
        isNull);
    expect(identity.reads, 0);
    expect(replacement.reads, 0);
    expect(relays.queries, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('connected sheet mounted inactive cannot start a queued review',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final identity = _Identity();
    final relays = _Relays();
    final route = _Routing(preferences: prefs);
    final target = NostrEvent.sign(
        privateKeyHex: '1' * 64,
        kind: 1,
        content: 'test',
        createdAt: 1700000000);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectedZapSheet(
                target: target,
                relays: const ['wss://relay.example'],
                identityService: identity,
                relayService: relays,
                routing: route))));
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!();
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final interrupted in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  ]) {
    for (final pendingRead in [false, true]) {
      testWidgets(
          'connected $interrupted expires ${pendingRead ? "pending review" : "consent"} permanently',
          (tester) async {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        addTearDown(() => tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final identity = _Identity();
        final relays = _Relays();
        final route = _Routing(preferences: prefs);
        final target = NostrEvent.sign(
            privateKeyHex: '1' * 64,
            kind: 1,
            content: 'focus fixture',
            createdAt: 1700000000);
        await tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ConnectedZapSheet(
                    target: target,
                    relays: const ['wss://relay.example'],
                    identityService: identity,
                    relayService: relays,
                    routing: route))));
        await tester.ensureVisible(find.byType(CheckboxListTile));
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump();
        final queued =
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
        if (pendingRead) {
          identity.pending = Completer<Identity?>();
          queued();
          await tester.pump();
          expect(identity.reads, 1);
        }
        final transition = <AppLifecycleState>[
          AppLifecycleState.inactive,
          if (interrupted != AppLifecycleState.inactive)
            AppLifecycleState.hidden,
          if (interrupted == AppLifecycleState.paused ||
              interrupted == AppLifecycleState.detached)
            AppLifecycleState.paused,
          if (interrupted == AppLifecycleState.detached)
            AppLifecycleState.detached,
        ];
        for (final state in transition) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        if (interrupted != AppLifecycleState.detached) {
          for (final state in transition.reversed.skip(1)) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
        }
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        queued(); // A callback captured before focus loss cannot re-arm it.
        identity.pending?.complete(null);
        await tester.pumpAndSettle();
        expect(identity.reads, pendingRead ? 1 : 0);
        expect(relays.queries, 0);
        expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
            isNull);
        final consent =
            tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
        expect(consent.value, isFalse);
        expect(consent.onChanged, isNull);
        expect(
            find.textContaining(
                'Payment review expired when the app lost focus'),
            findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
