import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/features/onboarding/getting_started_page.dart';
import 'package:molstr/features/onboarding/onboarding_page.dart';

void main() {
  testWidgets('first-run intro explains MolStr', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: GettingStartedPage(onFinished: doNothing)),
    );

    expect(find.text('Welcome to MolStr'), findsOneWidget);
    expect(find.text('Private by default'), findsOneWidget);
    expect(find.text('Your identity, your keys'), findsOneWidget);
    expect(find.text('You choose the relays'), findsOneWidget);
    expect(
        find.textContaining('private messages, zaps, and games'), findsNothing);
    expect(find.textContaining('zap creators over Lightning'), findsNothing);
    expect(
      find.textContaining(
        'request Lightning zap invoices for your external wallet',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Connected-wallet zaps require explicit review and confirmation.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Get started pushes onboarding; intro flag waits for it',
      (tester) async {
    var finished = false;
    await tester.pumpWidget(
      MaterialApp(
        home: GettingStartedPage(onFinished: () => finished = true),
      ),
    );

    await tester.scrollUntilVisible(
      find.text('Create account or sign in'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Create account or sign in'));
    await tester.pumpAndSettle();

    expect(find.byType(OnboardingPage), findsOneWidget);
    expect(finished, isFalse,
        reason: 'swapping the root home under a live route blank-screens the '
            'first import; the flag is set only when onboarding pops');
  });

  testWidgets('Skip goes to the app without onboarding', (tester) async {
    var finished = false;
    await tester.pumpWidget(
      MaterialApp(
        home: GettingStartedPage(onFinished: () => finished = true),
      ),
    );

    await tester.scrollUntilVisible(
      find.text('Skip for now — explore the app first'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Skip for now — explore the app first'));
    await tester.pumpAndSettle();

    expect(finished, isTrue);
    expect(find.byType(OnboardingPage), findsNothing);
  });
}

void doNothing() {}
