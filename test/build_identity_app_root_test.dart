import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/main.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/ui/widgets/build_identity_scope.dart';

void main() {
  testWidgets('real Android app root supplies the development identity',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dispatcher = tester.binding.platformDispatcher;
    final previous = dispatcher.onPlatformBrightnessChanged;
    addTearDown(() => dispatcher.onPlatformBrightnessChanged = previous);
    await tester.pumpWidget(MolStrApp(
        preferences: prefs,
        torProxyService: TorProxyService(preferences: prefs)));
    await tester.pumpAndSettle();
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
        'MolStr Dev');
    expect(find.text('Welcome to MolStr Dev'), findsOneWidget);
    expect(find.byType(BuildIdentityFrame), findsOneWidget);
    expect(find.byType(Banner), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
