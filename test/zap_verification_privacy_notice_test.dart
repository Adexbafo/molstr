// The app uses Flutter Material across supported toolchains.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/features/settings/zap_verification_privacy_notice.dart';

void main() {
  testWidgets(
      'notice describes explicit on-demand lookups without automatic enrollment',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
      body: ZapVerificationPrivacyNotice(),
    )));
    expect(find.text('Zap receipt verification: on demand'), findsOneWidget);
    expect(find.textContaining('User-initiated external-wallet zaps'),
        findsOneWidget);
    expect(find.textContaining('automatically check'), findsOneWidget);
    expect(find.textContaining('which Lightning address'), findsOneWidget);
    expect(find.textContaining('Without Tor'), findsOneWidget);
    expect(find.textContaining('fail closed'), findsOneWidget);
    expect(find.textContaining('Automatic zap notifications remain disabled'),
        findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });
}
