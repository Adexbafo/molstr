import 'package:molstr/features/onboarding/import_key_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/features/onboarding/connect_signer_page.dart';
import 'package:molstr/features/onboarding/onboarding_page.dart';

void main() {
  testWidgets('onboarding shows the identity choices', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: OnboardingPage()),
    );

    expect(find.text('Your identity belongs to you'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Create a new key'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Create a new key'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Import an existing key'),
      200,
      scrollable: find.byType(Scrollable).first,
    );

    expect(find.text('Import an existing key'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Connect a signer'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Connect a signer'), findsOneWidget);
  });

  testWidgets('Amber sign-in is shown on Android', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(
        const MaterialApp(home: OnboardingPage()),
      );
      await tester.scrollUntilVisible(
        find.text('Sign in with Amber'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Sign in with Amber'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Amber sign-in is hidden off Android', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(
        const MaterialApp(home: OnboardingPage()),
      );
      expect(find.text('Sign in with Amber'), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('remote signer connection input is obscured by default',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: ConnectSignerPage()),
    );

    expect(find.text('Bunker connection URL'), findsOneWidget);
    expect(
        tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
  });

  testWidgets('import page renders the key field', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: ImportKeyPage()),
    );

    expect(find.text('Import your Nostr identity'), findsOneWidget);
    expect(find.text('nsec key'), findsOneWidget);
  });
}
