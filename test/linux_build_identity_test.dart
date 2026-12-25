import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/app_build_identity.dart';
import 'package:molstr/features/onboarding/getting_started_page.dart';
import 'package:molstr/ui/widgets/build_identity_scope.dart';

Widget framed(AppBuildIdentity identity, Widget home) => MaterialApp(
    debugShowCheckedModeBanner: false,
    builder: (context, child) =>
        BuildIdentityFrame(identity: identity, child: child!),
    home: home);

void main() {
  for (final mode in AppRuntimeMode.values) {
    final identity =
        AppBuildIdentity(mode: mode, isAndroid: false, isLinux: true);
    final expectedName = switch (mode) {
      AppRuntimeMode.debug => 'MolStr Dev',
      AppRuntimeMode.profile => 'MolStr Profile',
      AppRuntimeMode.release => 'MolStr',
    };
    test('Linux $mode labels build mode without promising data isolation', () {
      expect(identity.displayName, expectedName);
      expect(identity.isAndroidDevelopment, isFalse);
      expect(identity.isDevelopment, mode != AppRuntimeMode.release);
      if (identity.isDevelopment) {
        expect(identity.developmentNotice,
            contains('share this user’s MolStr data and keyring'));
        expect(identity.developmentNotice,
            contains('does not create a separate installation'));
        expect(
            identity.developmentNotice, isNot(contains('separate local data')));
      } else {
        expect(identity.developmentNotice, isNull);
      }
    });
    test('Linux $mode About preserves actual metadata separately from branding',
        () {
      final description = identity.describeInstalledBuild(
          version: '0.1.1',
          buildNumber: '101',
          installedAppName: 'molstr',
          packageMetadata: 'molstr');
      expect(
          description,
          startsWith(
              '0.1.1 (build 101)\n${identity.modeLabel} · $expectedName\n'));
      expect(description,
          contains('Installed app name: molstr\nPackage metadata: molstr'));
      expect(description, isNot(contains('com.rizful.molstr.debug')));
      expect(description.contains('share this user’s'),
          mode != AppRuntimeMode.release);
      expect(
          identity.describeInstalledBuild(
              version: '',
              buildNumber: '101',
              installedAppName: '',
              packageMetadata: ''),
          'Version unavailable');
      expect(
          identity.describeInstalledBuild(
              version: '0.1.1',
              buildNumber: '',
              installedAppName: '',
              packageMetadata: ''),
          startsWith('0.1.1\n'));
    });
    testWidgets(
        'Linux $mode onboarding uses honest shared-data notice and ribbon',
        (tester) async {
      await tester
          .pumpWidget(framed(identity, GettingStartedPage(onFinished: () {})));
      expect(find.text('Welcome to $expectedName'), findsOneWidget);
      expect(
        find.byType(Banner),
        identity.isDevelopment ? findsOneWidget : findsNothing,
      );
      if (identity.developmentNotice != null) {
        expect(find.text(identity.developmentNotice!), findsOneWidget);
        expect(
          tester.widget<Banner>(find.byType(Banner)).message,
          identity.ribbon,
        );
      }
      expect(
          find.textContaining(
              'Your existing MolStr installation is not migrated or replaced.'),
          findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  test(
      'current factory detects Linux without changing unrelated platform policy',
      () {
    final previous = debugDefaultTargetPlatformOverride;
    addTearDown(() => debugDefaultTargetPlatformOverride = previous);
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      final identity = AppBuildIdentity.current();
      expect(identity.isLinux, platform == TargetPlatform.linux);
      expect(identity.isAndroid, platform == TargetPlatform.android);
      expect(
          identity.displayName,
          platform == TargetPlatform.linux || platform == TargetPlatform.android
              ? 'MolStr Dev'
              : 'MolStr');
    }
  });

  testWidgets('Linux scope replacement updates inherited name and modal routes',
      (tester) async {
    const neutral =
        AppBuildIdentity(mode: AppRuntimeMode.debug, isAndroid: false);
    const linux = AppBuildIdentity(
        mode: AppRuntimeMode.debug, isAndroid: false, isLinux: true);
    final selected = ValueNotifier<AppBuildIdentity>(neutral);
    addTearDown(selected.dispose);
    await tester.pumpWidget(ValueListenableBuilder<AppBuildIdentity>(
        valueListenable: selected,
        builder: (_, identity, child) => framed(
            identity,
            Builder(
                builder: (context) => Scaffold(
                    body: Text(
                        'Scope: ${BuildIdentityScope.nameOf(context)}'))))));
    expect(find.text('Scope: MolStr'), findsOneWidget);
    selected.value = linux;
    await tester.pumpAndSettle();
    expect(find.text('Scope: MolStr Dev'), findsOneWidget);
    final context = tester.element(find.text('Scope: MolStr Dev'));
    showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
            content: Text('Review: ${BuildIdentityScope.nameOf(context)}')));
    await tester.pumpAndSettle();
    expect(find.text('Review: MolStr Dev'), findsOneWidget);
    expect(find.byType(Banner), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
