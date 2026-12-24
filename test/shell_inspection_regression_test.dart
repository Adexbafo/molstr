import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/app_build_identity.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:molstr/ui/shell/adaptive_shell.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr/ui/widgets/build_identity_scope.dart';

Widget _shell(
        {AppBuildIdentity? identity,
        double scale = 1,
        MolStrFont font = MolStrFont.inter,
        ValueChanged<int>? onSelect}) =>
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: MolStrTheme.forPreset(MolStrPreset.paper, font),
      builder: (context, child) {
        final content = MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!);
        return identity == null
            ? content
            : BuildIdentityFrame(identity: identity, child: content);
      },
      home: AdaptiveShell(
        labels: molstrTabLabels,
        icons: molstrTabIcons,
        unreadCounts: const [0, 0, 0, 0, 0, 0, 0, 0],
        currentIndex: 0,
        bottomNavSelectedIndex: 0,
        onDestinationSelected: onSelect ?? (_) {},
        body: const SizedBox.expand(),
        torEnabled: false,
        relays: const [],
        onOpenRelaySettings: () {},
        onCompose: () {},
      ),
    );

void main() {
  for (final width in [390.0, 1100.0]) {
    for (final android in [true, false]) {
      for (final mode in AppRuntimeMode.values) {
        testWidgets(
            '$mode ${android ? "Android" : "Linux"} branding at $width has no redundant mode chip',
            (tester) async {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final identity = AppBuildIdentity(
              mode: mode, isAndroid: android, isLinux: !android);
          await tester.pumpWidget(_shell(identity: identity));
          await tester.pumpAndSettle();
          expect(find.text(identity.displayName), findsOneWidget);
          expect(find.text('DEV'), findsNothing);
          expect(find.text('PROFILE'), findsNothing);
          if (identity.isDevelopment) {
            expect(find.byType(Banner), findsOneWidget);
            expect(tester.widget<Banner>(find.byType(Banner)).message,
                identity.ribbon);
          } else {
            expect(find.byType(Banner), findsNothing);
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final width in [760.0, 1100.0]) {
    for (final font in MolStrFont.values) {
      for (final scale in [1.0, 1.5]) {
        testWidgets('rail labels stay single-line at $width, ${scale}x, $font',
            (tester) async {
          tester.view.physicalSize = Size(width, 1200);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          var selected = -1;
          await tester.pumpWidget(_shell(
              font: font, scale: scale, onSelect: (index) => selected = index));
          await tester.pumpAndSettle();
          expect(find.byType(NavigationRail), findsOneWidget);
          expect(find.byType(NavigationBar), findsNothing);
          for (final label in molstrTabLabels) {
            final finder = find.descendant(
                of: find.byType(NavigationRail), matching: find.text(label));
            expect(finder, findsOneWidget);
            final text = tester.widget<Text>(finder);
            expect(text.maxLines, 1);
            expect(text.softWrap, isFalse);
            final paragraph = tester.renderObject<RenderParagraph>(finder);
            if (scale == 1.0) {
              expect(paragraph.didExceedMaxLines, isFalse, reason: label);
            }
            expect(find.ancestor(of: finder, matching: find.byTooltip(label)),
                findsOneWidget);
            final lines = paragraph
                .getBoxesForSelection(
                    TextSelection(baseOffset: 0, extentOffset: label.length))
                .map((b) => b.top)
                .toSet();
            expect(lines, hasLength(1),
                reason: '$label must not split across rows');
          }
          final notifications = find.descendant(
              of: find.byType(NavigationRail),
              matching: find.text('Notifications'));
          await tester.tap(notifications);
          await tester.pumpAndSettle();
          expect(selected, MolStrTab.notifications.index);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
