import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/features/messages/encrypted_upload_dialog.dart';

Future<void> _chooseCustom(WidgetTester tester) async {
  await tester.tap(find.byType(DropdownButtonFormField<String>));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Custom server…').last);
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byType(TextField));
}

void main() {
  testWidgets(
      'preset selection is explicit, returns exact URL and resets on reopen',
      (tester) async {
    String? selected;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      selected = await showEncryptedUploadDialog(context);
                    },
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('HTTP 415'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('nostr.download').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Files may expire'), findsOneWidget);
    expect(selected, isNull);
    await tester.tap(find.text('Encrypt & upload'));
    await tester.pumpAndSettle();
    expect(selected, 'https://nostr.download');
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('HTTP 415'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('cdn.hzrd149.com').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('HTTP 401'), findsOneWidget);
    await tester.tap(find.text('Encrypt & upload'));
    await tester.pumpAndSettle();
    expect(selected, 'https://cdn.hzrd149.com');
    expect(tester.takeException(), isNull);
  },
      variant: TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.linux}));

  testWidgets('server dropdown remains usable on a narrow Android viewport',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? selected;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      selected = await showEncryptedUploadDialog(context);
                    },
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('nostr.download').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Encrypt & upload'));
    await tester.pumpAndSettle();
    expect(selected, 'https://nostr.download');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('blank custom URL cannot be confirmed', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showEncryptedUploadDialog(context),
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await _chooseCustom(tester);
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    final button = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Encrypt & upload'));
    expect(button.onPressed, isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'focused server field survives confirm and reverse route transition',
      (tester) async {
    String? selected;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      selected = await showEncryptedUploadDialog(context);
                    },
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await _chooseCustom(tester);
    await tester.enterText(find.byType(TextField), 'https://nostr.download');
    await tester.pump();
    await tester.ensureVisible(find.text('Encrypt & upload'));
    await tester.tap(find.text('Encrypt & upload'));
    // DialogRoute.popped completes before its reverse animation and teardown.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(selected, 'https://nostr.download');
  },
      variant: TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.linux}));
  for (final dismissal in ['Cancel', 'back', 'barrier']) {
    testWidgets('focused field survives $dismissal dismissal', (tester) async {
      var completed = false;
      String? selected = 'not completed';
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () async {
                        selected = await showEncryptedUploadDialog(context);
                        completed = true;
                      },
                      child: const Text('Open'))))));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await _chooseCustom(tester);
      await tester.enterText(find.byType(TextField), 'https://nostr.download');
      await tester.pump();
      if (dismissal == 'Cancel') {
        await tester.tap(find.text('Cancel'));
      } else if (dismissal == 'back') {
        Navigator.of(tester.element(find.byType(TextField))).pop();
      } else {
        await tester.tapAt(const Offset(5, 5));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(completed, isTrue);
      expect(selected, isNull);
    },
        variant: TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.linux}));
  }

  testWidgets('confirm trims selection; reopening owns a fresh controller',
      (tester) async {
    final results = <String?>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      results.add(await showEncryptedUploadDialog(context));
                    },
                    child: const Text('Open'))))));
    for (var attempt = 0; attempt < 2; attempt++) {
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await _chooseCustom(tester);
      final controller =
          tester.widget<TextField>(find.byType(TextField)).controller!;
      expect(controller.text, 'https://blossom.primal.net');
      await tester.enterText(
          find.byType(TextField), '  https://nostr.download  ');
      await tester.tap(find.text('Encrypt & upload'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.takeException(), isNull);
      // The field is still mounted while the route animates away.
      expect(controller.text, '  https://nostr.download  ');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(() => controller.addListener(() {}), throwsFlutterError);
    }
    expect(results, ['https://nostr.download', 'https://nostr.download']);
  },
      variant: TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.linux}));

  testWidgets('removing app while focused dialog is open cleans up safely',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showEncryptedUploadDialog(context),
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await _chooseCustom(tester);
    await tester.enterText(find.byType(TextField), 'https://nostr.download');
    final controller =
        tester.widget<TextField>(find.byType(TextField)).controller!;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(() => controller.addListener(() {}), throwsFlutterError);
  },
      variant: TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.linux}));
}
