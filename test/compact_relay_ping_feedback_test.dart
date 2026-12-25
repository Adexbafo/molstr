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
  _Route(SharedPreferences preferences) : super(preferences: preferences);
  int generation = 0;
  final listeners = <VoidCallback>{};
  @override
  bool get isInstalled => true;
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
    final result = Completer<List<RelayHealth>>();
    pending.add(result);
    return result.future;
  }

  void finish(int index, {bool ok = true}) => pending[index].complete([
        for (final relay in requests[index])
          RelayHealth(relay: relay, ok: ok, latencyMs: ok ? 12 : null),
      ]);
}

Future<void> _show(WidgetTester tester, _Route route, _Health health,
    ValueNotifier<List<String>> relays,
    {double width = 390, double scale = 1}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
  });
  await tester.pumpWidget(MaterialApp(
    theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
    builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!),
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
      ),
    ),
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Tor Off · ${relays.value.length}'));
  await tester.pumpAndSettle();
}

Finder get _sheet => find.byType(BottomSheet);
Finder _inside(Finder matching) =>
    find.descendant(of: _sheet, matching: matching);
Finder get _ping => _inside(find.widgetWithText(OutlinedButton, 'Ping relays'));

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
      'compact Ping shows progress and disables repeat taps inside open sheet',
      (tester) async {
    await _show(tester, route, health, relays);
    expect(health.requests, isEmpty);
    await tester.tap(_ping);
    await tester.pump();
    expect(health.requests.length, 1);
    // Finish even when the old UI assertion fails: no pending test-only I/O.
    try {
      expect(_inside(find.text('Checking…')), findsOneWidget);
      expect(_inside(find.byType(CircularProgressIndicator)), findsOneWidget);
      final button = tester.widget<OutlinedButton>(
          _inside(find.widgetWithText(OutlinedButton, 'Checking…')));
      expect(button.onPressed, isNull);
    } finally {
      health.finish(0);
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'compact Ping result is visible inside sheet without dismissing it',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    health.finish(0);
    await tester.pumpAndSettle();
    expect(_sheet, findsOneWidget);
    expect(_inside(find.text('1 of 1 checked relays reachable (last check)')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('opening rebuilding and reopening never starts a check',
      (tester) async {
    await _show(tester, route, health, relays);
    expect(health.requests, isEmpty);
    await tester.pump(const Duration(seconds: 10));
    expect(health.requests, isEmpty);
    await tester.tapAt(const Offset(20, 200));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tor Off · 1'));
    await tester.pumpAndSettle();
    expect(health.requests, isEmpty);
  });

  testWidgets(
      'an already captured compact callback cannot admit duplicate checks',
      (tester) async {
    await _show(tester, route, health, relays);
    final ping = tester.widget<OutlinedButton>(_ping).onPressed!;
    ping();
    ping();
    await tester.pump();
    expect(health.requests.length, 1);
    health.finish(0);
    await tester.pumpAndSettle();
  });

  testWidgets(
      'transport failure has visible inline feedback and permits an explicit retry',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    health.pending[0].completeError(StateError('synthetic transport failure'));
    await tester.pumpAndSettle();
    expect(
        _inside(find.text(
            'Relay check unavailable. No new reachability result is shown.')),
        findsOneWidget);
    expect(tester.widget<OutlinedButton>(_ping).onPressed, isNotNull);
    expect(health.requests.length, 1);
    await tester.tap(_ping);
    health.finish(1);
    await tester.pumpAndSettle();
    expect(_inside(find.text('1 of 1 checked relays reachable (last check)')),
        findsOneWidget);
    expect(health.requests.length, 2);
  });

  testWidgets(
      'unreachable relays are a visible zero result not a silent failure',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    health.finish(0, ok: false);
    await tester.pumpAndSettle();
    expect(_inside(find.text('0 of 1 checked relays reachable (last check)')),
        findsOneWidget);
  });

  testWidgets('routing change retires inline results and captured sheet action',
      (tester) async {
    await _show(tester, route, health, relays);
    final ping = tester.widget<OutlinedButton>(_ping).onPressed!;
    ping();
    await tester.pump();
    route.change();
    await tester.pump();
    expect(_inside(find.textContaining('context changed')), findsOneWidget);
    health.finish(0);
    await tester.pumpAndSettle();
    expect(
        _inside(find.textContaining('checked relays reachable')), findsNothing);
    expect(tester.widget<OutlinedButton>(_ping).onPressed, isNull);
    ping();
    await tester.pump();
    expect(health.requests.length, 1);
  });

  testWidgets(
      'relay list change while checking never displays old context completion',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    await tester.pump();
    relays.value = ['wss://b.example'];
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 2));
    expect(_inside(find.textContaining('context changed')), findsOneWidget);
    health.finish(0);
    await tester.pumpAndSettle();
    expect(
        _inside(find.textContaining('checked relays reachable')), findsNothing);
  });

  testWidgets(
      'completed inline result clears after a relay-list update without new probing',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    health.finish(0);
    await tester.pumpAndSettle();
    expect(_inside(find.textContaining('checked relays reachable')),
        findsOneWidget);
    relays.value = ['wss://b.example'];
    await tester.pumpAndSettle();
    expect(
        _inside(find.textContaining('checked relays reachable')), findsNothing);
    expect(_inside(find.textContaining('context changed')), findsOneWidget);
    expect(health.requests.length, 1);
  });

  testWidgets('reopened sheet observes admitted progress without another probe',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    await tester.pump();
    await tester.tapAt(const Offset(20, 200));
    // No pumpAndSettle while the progress spinner is intentionally active.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Tor Off · 1'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(health.requests.length, 1);
    expect(_inside(find.text('Checking…')), findsOneWidget);
    health.finish(0);
    await tester.pumpAndSettle();
    expect(_inside(find.textContaining('checked relays reachable')),
        findsOneWidget);
  });

  testWidgets(
      'disposal during admitted I/O has no late modal update or extra probe',
      (tester) async {
    await _show(tester, route, health, relays);
    await tester.tap(_ping);
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    health.finish(0);
    await tester.pumpAndSettle();
    expect(health.requests.length, 1);
    expect(tester.takeException(), isNull);
    expect(route.listeners, isEmpty);
  });

  testWidgets(
      'desktop dialog retains its existing controls and snackbar presentation',
      (tester) async {
    await _show(tester, route, health, relays, width: 1100);
    expect(_sheet, findsNothing);
    final dialog = find.byType(AlertDialog);
    final ping = find.descendant(
        of: dialog,
        matching: find.widgetWithText(OutlinedButton, 'Ping relays'));
    await tester.tap(ping);
    await tester.pump();
    expect(find.descendant(of: dialog, matching: find.text('Checking…')),
        findsNothing);
    health.finish(0);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: dialog,
            matching: find.textContaining('checked relays reachable')),
        findsNothing);
    expect(
        find.descendant(
            of: find.byType(SnackBar),
            matching:
                find.text('1 of 1 checked relays reachable (last check)')),
        findsOneWidget);
  });

  testWidgets('empty relay list disables compact Ping without I/O',
      (tester) async {
    relays.value = [];
    await _show(tester, route, health, relays);
    expect(tester.widget<OutlinedButton>(_ping).onPressed, isNull);
    expect(health.requests, isEmpty);
  });

  testWidgets(
      'large-text compact feedback remains scrollable without layout exceptions',
      (tester) async {
    await _show(tester, route, health, relays, scale: 2);
    await tester.ensureVisible(_ping);
    await tester.tap(_ping);
    health.finish(0);
    await tester.pumpAndSettle();
    final result =
        _inside(find.text('1 of 1 checked relays reachable (last check)'));
    await tester.ensureVisible(result);
    await tester.pumpAndSettle();
    expect(result, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
