import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:molstr/ui/shell/adaptive_shell.dart';

Widget _shell({
  required VoidCallback onCompose,
  Widget? body,
  List<String> relays = const ['wss://a.example', 'wss://b.example'],
  ValueChanged<int>? onDestinationSelected,
}) {
  return MaterialApp(
    home: AdaptiveShell(
      labels: molstrTabLabels,
      icons: molstrTabIcons,
      unreadCounts: const [0, 0, 0, 0, 0, 0, 0, 0],
      currentIndex: 0,
      bottomNavSelectedIndex: 0,
      onDestinationSelected: onDestinationSelected ?? (_) {},
      body: body ?? const SizedBox.expand(),
      torEnabled: false,
      relays: relays,
      onOpenRelaySettings: () {},
      onCompose: onCompose,
    ),
  );
}

Future<void> _pumpAtSize(WidgetTester tester, Size size, Widget child) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(child);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('compact layout (<600dp) uses a bottom NavigationBar',
      (tester) async {
    await _pumpAtSize(
        tester,
        const Size(480, 800),
        _shell(
          onCompose: () {},
        ));

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('Tor Off · 2'), findsOneWidget);
  });

  testWidgets('medium layout (600–840dp) uses a rail and no status pane',
      (tester) async {
    await _pumpAtSize(
        tester,
        const Size(760, 800),
        _shell(
          onCompose: () {},
        ));

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Status'), findsNothing);
  });

  testWidgets('expanded layout (>=840dp) adds the status pane', (tester) async {
    await _pumpAtSize(
        tester,
        const Size(1100, 800),
        _shell(
          onCompose: () {},
        ));

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('Status'), findsOneWidget);
    expect(find.text('Tor off'), findsOneWidget);
    expect(find.text('2 relays configured'), findsOneWidget);
    expect(find.text('wss://a.example'), findsOneWidget);
    expect(find.text('wss://b.example'), findsOneWidget);
  });

  testWidgets(
      'compact bottom bar shows the six primary destinations, icons only',
      (tester) async {
    await _pumpAtSize(
        tester,
        const Size(480, 800),
        _shell(
          onCompose: () {},
        ));

    expect(find.byType(NavigationDestination), findsNWidgets(6));
    // Day-3 beta #4: Games is a direct top-bar icon next to the Settings
    // gear instead of hiding inside the ⋮ menu. (The ⋮ overflow is removed
    // from the shell app bar; profile pages still use ⋮ for their own menus,
    // so we assert on the Games icon rather than a global ⋮ absence.)
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(find.byIcon(Icons.sports_esports_outlined), findsOneWidget);
  });

  testWidgets('Games top-bar icon navigates to Games', (tester) async {
    var selected = -1;
    await _pumpAtSize(
      tester,
      const Size(480, 800),
      _shell(onCompose: () {}, onDestinationSelected: (i) => selected = i),
    );

    await tester.tap(find.byIcon(Icons.sports_esports_outlined));
    await tester.pumpAndSettle();

    expect(selected, MolStrTab.games.index);
  });

  testWidgets('privacy pill opens the inspector sheet on compact windows',
      (tester) async {
    await _pumpAtSize(
        tester,
        const Size(480, 800),
        _shell(
          onCompose: () {},
        ));

    await tester.tap(find.text('Tor Off · 2'));
    await tester.pumpAndSettle();

    expect(find.text('Direct connection'), findsOneWidget);
    expect(find.text('Relays (2)'), findsOneWidget);
    expect(find.text('Relay settings'), findsOneWidget);
  });

  testWidgets('pressing N composes a new note', (tester) async {
    var composed = false;
    await _pumpAtSize(
        tester,
        const Size(760, 800),
        _shell(
          onCompose: () => composed = true,
        ));

    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(composed, isTrue);
  });

  testWidgets('pressing N while typing in a text field does not compose',
      (tester) async {
    var composed = false;
    await _pumpAtSize(
      tester,
      const Size(760, 800),
      _shell(
        onCompose: () => composed = true,
        body: Center(
          child: TextField(
            controller: TextEditingController(),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(composed, isFalse);
  });

  testWidgets('Escape on the shell itself is a safe no-op', (tester) async {
    await _pumpAtSize(
        tester,
        const Size(760, 800),
        _shell(
          onCompose: () {},
        ));

    // Nothing is on the navigation stack above home: Esc must not throw or
    // navigate anywhere.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AdaptiveShell), findsOneWidget);
  });
}
