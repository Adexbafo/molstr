import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/relay_health.dart';
import 'package:molstr/ui/shell/adaptive_shell.dart';
import 'package:molstr/ui/theme/app_theme.dart';

class _Route extends TorProxyService {
  _Route(SharedPreferences prefs) : super(preferences: prefs);
  int generation = 0;
  bool enabled = false;
  final listeners = <VoidCallback>{};
  @override
  bool get isInstalled => true;
  @override
  int get routingGeneration => generation;
  @override
  TorProxyConfig get config =>
      TorProxyConfig(enabled: enabled, host: '127.0.0.1', port: 9050);
  @override
  void addRoutingListener(VoidCallback callback) => listeners.add(callback);
  @override
  void removeRoutingListener(VoidCallback callback) =>
      listeners.remove(callback);
  void flip() {
    generation++;
    enabled = !enabled;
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
    final result = Completer<List<RelayHealth>>();
    pending.add(result);
    return result.future;
  }

  @override
  Future<RelayHealth> measure(String relay) async =>
      (await measureAll([relay])).single;
  void finish(int i) => pending[i].complete([
        for (final relay in requests[i])
          RelayHealth(relay: relay, ok: true, latencyMs: 17),
      ]);
}

Future<void> _show(WidgetTester tester, _Route route, _Health health,
    ValueNotifier<List<String>> relays) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
    home: ValueListenableBuilder<List<String>>(
        valueListenable: relays,
        builder: (_, value, child) => AdaptiveShell(
              labels: molstrTabLabels,
              icons: molstrTabIcons,
              unreadCounts: const [0, 0, 0, 0, 0, 0, 0, 0],
              currentIndex: 0,
              bottomNavSelectedIndex: 0,
              onDestinationSelected: (_) {},
              body: const SizedBox.expand(),
              torEnabled: false,
              routing: route,
              relayHealthOverride: health,
              relays: value,
              onOpenRelaySettings: () {},
              onCompose: () {},
            )),
  ));
  await tester.pumpAndSettle();
}

Finder get _ping => find.widgetWithText(FilledButton, 'Ping relays');

void main() {
  late _Route route;
  late _Health health;
  late ValueNotifier<List<String>> relays;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    route = _Route(await SharedPreferences.getInstance());
    health = _Health();
    relays = ValueNotifier(['wss://a.example']);
  });
  tearDown(() {
    relays.dispose();
    expect(route.listeners, isEmpty);
  });

  testWidgets(
      'pane clears stale whole-list result when configured relays change',
      (tester) async {
    await _show(tester, route, health, relays);
    expect(health.requests, isEmpty);
    await tester.tap(_ping);
    await tester.pump();
    expect(health.requests.length, 1);
    relays.value = ['wss://b.example'];
    await tester.pump();
    health.finish(0);
    await tester.pumpAndSettle();
    expect(find.textContaining('checked relays reachable'), findsNothing);
    expect(find.text('wss://b.example'), findsOneWidget);
    expect(tester.widget<FilledButton>(_ping).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'route event updates configured wording and clears last-check data',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    health.finish(0);
    await tester.pumpAndSettle();
    expect(find.textContaining('checked relays reachable'), findsOneWidget);
    route.flip();
    await tester.pumpAndSettle();
    expect(find.text('Tor enabled'), findsOneWidget);
    expect(find.text('Tor On · 1'), findsOneWidget);
    expect(find.textContaining('checked relays reachable'), findsNothing);
    await tester.tap(find.text('Tor On · 1'));
    await tester.pumpAndSettle();
    expect(find.textContaining('does not verify'), findsOneWidget);
    expect(find.textContaining('External wallets'), findsOneWidget);
    expect(find.text('Tor active'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'privacy Ping callbacks share capacity and reject a stale inspector scope',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(find.text('Tor Off · 1'));
    await tester.pumpAndSettle();
    final ping = tester
        .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Ping relays'))
        .onPressed!;
    ping();
    ping();
    await tester.pump();
    expect(health.requests.length, 1);
    relays.value = ['wss://b.example'];
    await tester.pump();
    health.finish(0);
    await tester.pumpAndSettle();
    expect(find.textContaining('checked relays reachable'), findsNothing);
    ping();
    await tester.pump();
    expect(health.requests.length, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('queued per-relay Ping cannot resurrect a removed relay result',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(find.byTooltip('Relay actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ping relay'));
    await tester.pump();
    expect(health.requests.single, ['wss://a.example']);
    relays.value = ['wss://b.example'];
    await tester.pump();
    health.finish(0);
    await tester.pumpAndSettle();
    expect(find.text('17 ms'), findsNothing);
    expect(find.textContaining('checked relays reachable'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
