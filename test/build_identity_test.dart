import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/app_build_identity.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:molstr/features/onboarding/getting_started_page.dart';
import 'package:molstr/ui/shell/adaptive_shell.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:molstr/ui/widgets/build_identity_scope.dart';

const dev = AppBuildIdentity(mode: AppRuntimeMode.debug, isAndroid: true);

Widget framed(AppBuildIdentity identity, Widget home) => MaterialApp(
    debugShowCheckedModeBanner: false,
    builder: (context, child) =>
        BuildIdentityFrame(identity: identity, child: child!),
    home: home);

void main() {
  test('Android names follow build mode, not Git branch or a user preference',
      () {
    expect(dev.displayName, 'MolStr Dev');
    expect(dev.isAndroidDevelopment, isTrue);
    expect(
        const AppBuildIdentity(mode: AppRuntimeMode.profile, isAndroid: true)
            .displayName,
        'MolStr Profile');
    const release =
        AppBuildIdentity(mode: AppRuntimeMode.release, isAndroid: true);
    expect(release.displayName, 'MolStr');
    expect(release.isAndroidDevelopment, isFalse);
  });

  test('non-Android names and installation policy stay unchanged', () {
    for (final mode in AppRuntimeMode.values) {
      final identity = AppBuildIdentity(mode: mode, isAndroid: false);
      expect(identity.displayName, 'MolStr');
      expect(identity.isAndroidDevelopment, isFalse);
    }
  });

  for (final mode in AppRuntimeMode.values) {
    testWidgets(
        'onboarding identifies Android $mode without implying migration',
        (tester) async {
      final identity = AppBuildIdentity(mode: mode, isAndroid: true);
      await tester
          .pumpWidget(framed(identity, GettingStartedPage(onFinished: () {})));
      expect(find.text('Welcome to ${identity.displayName}'), findsOneWidget);
      expect(
          find.textContaining(
              'Your existing MolStr installation is not migrated or replaced.'),
          mode == AppRuntimeMode.release ? findsNothing : findsOneWidget);
      expect(
        find.byType(Banner),
        mode == AppRuntimeMode.release ? findsNothing : findsOneWidget,
      );
      if (mode != AppRuntimeMode.release) {
        expect(
          tester.widget<Banner>(find.byType(Banner)).message,
          identity.ribbon,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('development scope and ribbon cover pushed pages and dialogs',
      (tester) async {
    await tester.pumpWidget(framed(dev, const Scaffold(body: Text('Start'))));
    final context = tester.element(find.text('Start'));
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (context) => Scaffold(
            body: Text('Route: ${BuildIdentityScope.nameOf(context)}'))));
    await tester.pumpAndSettle();
    expect(find.text('Route: MolStr Dev'), findsOneWidget);
    expect(find.byType(Banner), findsOneWidget);
    final routeContext = tester.element(find.text('Route: MolStr Dev'));
    showDialog<void>(
        context: routeContext,
        builder: (context) => AlertDialog(
            content: Text('Dialog: ${BuildIdentityScope.nameOf(context)}')));
    await tester.pumpAndSettle();
    expect(find.text('Dialog: MolStr Dev'), findsOneWidget);
    expect(find.byType(Banner), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final mode in [AppRuntimeMode.debug, AppRuntimeMode.profile]) {
    testWidgets('compact $mode title remains layout-safe at 320px and 1.24x',
        (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final identity = AppBuildIdentity(mode: mode, isAndroid: true);
      await tester.pumpWidget(MaterialApp(
          theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
          debugShowCheckedModeBanner: false,
          builder: (context, child) => BuildIdentityFrame(
              identity: identity,
              child: MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(1.24)),
                  child: child!)),
          home: AdaptiveShell(
              labels: molstrTabLabels,
              icons: molstrTabIcons,
              unreadCounts: const [0, 0, 0, 0, 0, 0, 0, 0],
              currentIndex: 0,
              bottomNavSelectedIndex: 0,
              onDestinationSelected: (_) {},
              body: const SizedBox.expand(),
              torEnabled: false,
              relays: const [],
              onOpenRelaySettings: () {},
              onCompose: () {})));
      await tester.pumpAndSettle();
      expect(find.text(identity.displayName), findsOneWidget);
      expect(find.byType(Banner), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('entry point and system notification title use the shared identity', () {
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('title: AppBuildIdentity.current().displayName'));
    expect(main, contains('return BuildIdentityFrame('));
    final notifier =
        File('lib/core/notifications/system_notifier.dart').readAsStringSync();
    expect(notifier, contains('title: AppBuildIdentity.current().displayName'));
  });
}
