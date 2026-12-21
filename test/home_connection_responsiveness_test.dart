import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/app_build_identity.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/home/home_feed_page.dart';
import 'package:molstr/ui/shell/adaptive_shell.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr/ui/widgets/build_identity_scope.dart';

// UI diagnostic fixtures only. This harness exercises the real Home page,
// adaptive shell and runtime-identity frame, not networking, native keyring,
// verification, the full application's startup work, or hardware performance.
const _relayUrl = 'wss://example.invalid';
const _failure =
    'Could not connect to any configured relay. Check your internet '
    'connection or relay URLs.';

FeedResult _result(bool connected) => FeedResult(
      notes: const [],
      profiles: const {},
      noteRelays: const {},
      connectedRelays: connected ? const [_relayUrl] : const [],
      failedRelays: connected ? const [] : const [_relayUrl],
    );

class _PendingRelay extends RelayService {
  final requests = <Completer<FeedResult>>[];

  @override
  Future<FeedResult> fetchFeed(List<String> relays,
      {int limit = 20,
      List<String>? authors,
      void Function(String status)? onStatus}) {
    final pending = Completer<FeedResult>();
    requests.add(pending);
    onStatus?.call('Diagnostic relay request pending');
    return pending.future;
  }
}

class _Harness extends StatefulWidget {
  const _Harness(this.relay);
  final _PendingRelay relay;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  int selected = 0;
  bool dark = false;
  int homeRequests = 0;

  void toggleTheme() => setState(() => dark = !dark);

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: MolStrTheme.forPreset(
            dark ? MolStrPreset.nightInk : MolStrPreset.paper),
        builder: (context, child) => BuildIdentityFrame(
            identity: AppBuildIdentity.current(), child: child!),
        home: AdaptiveShell(
          labels: molstrTabLabels,
          icons: molstrTabIcons,
          unreadCounts: const [0, 0, 0, 0, 0, 0, 0, 0],
          currentIndex: selected,
          bottomNavSelectedIndex: 0,
          onDestinationSelected: (index) => setState(() => selected = index),
          body: IndexedStack(index: selected, children: [
            HomeFeedPage(
              relayService: widget.relay,
              relays: const [_relayUrl],
              onOpenRelaySettings: () => setState(() => selected = 7),
              onConnected: () => homeRequests++,
              loadImages: false,
            ),
            for (var i = 1; i < 8; i++)
              Center(child: Text('Diagnostic tab $i')),
          ]),
          torEnabled: false,
          relays: const [_relayUrl],
          onOpenRelaySettings: () => setState(() => selected = 7),
          onCompose: () {},
        ),
      );
}

Future<_HarnessState> _show(WidgetTester tester, _PendingRelay relay) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_Harness(relay));
  await tester.pumpAndSettle();
  return tester.state<_HarnessState>(find.byType(_Harness));
}

Future<void> _start(WidgetTester tester) async {
  await tester.tap(find.text('Connect & load recent notes'));
  await tester.pump();
}

void linuxTestWidgets(String description, WidgetTesterCallback callback) =>
    testWidgets(description, callback,
        variant: TargetPlatformVariant({TargetPlatform.linux}));

void main() {
  linuxTestWidgets('Linux frame leaves Home manual with no implicit request',
      (tester) async {
    final relay = _PendingRelay();
    final state = await _show(tester, relay);
    expect(relay.requests, isEmpty);
    expect(state.homeRequests, 0);
    expect(find.text('Connect & load recent notes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  linuxTestWidgets(
      'first explicit Linux Home click starts and completes one request',
      (tester) async {
    final relay = _PendingRelay();
    final state = await _show(tester, relay);
    await _start(tester);
    expect(relay.requests, hasLength(1));
    expect(state.homeRequests, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Diagnostic relay request pending'), findsOneWidget);
    relay.requests.single.complete(_result(true));
    await tester.pumpAndSettle();
    expect(find.text('1/1 relays connected · 0 items'), findsOneWidget);
    expect(find.text(_failure), findsNothing);
    expect(tester.takeException(), isNull);
  });

  linuxTestWidgets(
      'Linux shell accepts navigation during a pending Home request',
      (tester) async {
    final relay = _PendingRelay();
    final state = await _show(tester, relay);
    await _start(tester);
    await tester.tap(find.byIcon(Icons.settings_outlined).first);
    await tester.pump();
    expect(state.selected, MolStrTab.settings.index);
    expect(find.text('Diagnostic tab 7'), findsOneWidget);
    expect(relay.requests, hasLength(1));
    relay.requests.single.complete(_result(true));
    await tester.pumpAndSettle();
    expect(find.text('Diagnostic tab 7'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  linuxTestWidgets(
      'Linux identity/theme rebuild preserves a pending Home request',
      (tester) async {
    final relay = _PendingRelay();
    final state = await _show(tester, relay);
    await _start(tester);
    final homeState = tester.state(find.byType(HomeFeedPage));
    state.toggleTheme();
    await tester.pump();
    expect(tester.state(find.byType(HomeFeedPage)), same(homeState));
    expect(relay.requests, hasLength(1));
    relay.requests.single.complete(_result(true));
    await tester.pumpAndSettle();
    expect(find.text('1/1 relays connected · 0 items'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  linuxTestWidgets(
      'a failed Linux Home attempt can recover through one explicit Retry',
      (tester) async {
    final relay = _PendingRelay();
    await _show(tester, relay);
    await _start(tester);
    relay.requests.single.complete(_result(false));
    await tester.pumpAndSettle();
    expect(find.text(_failure), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(relay.requests, hasLength(2));
    relay.requests.last.complete(_result(true));
    await tester.pumpAndSettle();
    expect(find.text('1/1 relays connected · 0 items'), findsOneWidget);
    expect(find.text(_failure), findsNothing);
    expect(tester.takeException(), isNull);
  });

  linuxTestWidgets(
      'pending Linux Retry should replace stale failure with progress',
      (tester) async {
    final relay = _PendingRelay();
    await _show(tester, relay);
    await _start(tester);
    relay.requests.single.complete(_result(false));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(relay.requests, hasLength(2));
    // Complete before assertions so a failure leaves no hanging fixture work.
    final staleFailureVisible = find.text(_failure).evaluate().isNotEmpty;
    final progressVisible =
        find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
    final statusVisible =
        find.text('Diagnostic relay request pending').evaluate().isNotEmpty;
    relay.requests.last.complete(_result(true));
    await tester.pumpAndSettle();
    expect(staleFailureVisible, isFalse,
        reason: 'A pending retry must not look like a completed failure.');
    expect(progressVisible, isTrue);
    expect(statusVisible, isTrue);
  });

  linuxTestWidgets(
      'a second failed attempt does not claim an unreadable feed was kept',
      (tester) async {
    final relay = _PendingRelay();
    await _show(tester, relay);
    await _start(tester);
    relay.requests.single.complete(_result(false));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    relay.requests.last.complete(_result(false));
    await tester.pumpAndSettle();
    expect(find.text(_failure), findsOneWidget);
    expect(find.text('Refresh failed. Keeping the previously loaded feed.'),
        findsNothing);
    expect(relay.requests, hasLength(2));
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(relay.requests, hasLength(3));
    relay.requests.last.complete(_result(true));
    await tester.pumpAndSettle();
    expect(find.text('1/1 relays connected · 0 items'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  linuxTestWidgets(
      'shell navigation stays available during an explicit pending Retry',
      (tester) async {
    final relay = _PendingRelay();
    final state = await _show(tester, relay);
    await _start(tester);
    relay.requests.single.complete(_result(false));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.settings_outlined).first);
    await tester.pump();
    expect(state.selected, MolStrTab.settings.index);
    expect(find.text('Diagnostic tab 7'), findsOneWidget);
    relay.requests.last.complete(_result(true));
    await tester.pumpAndSettle();
    expect(find.text('Diagnostic tab 7'), findsOneWidget);
    expect(relay.requests, hasLength(2));
    expect(tester.takeException(), isNull);
  });
}
