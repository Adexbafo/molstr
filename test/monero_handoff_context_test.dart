import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/ui/payments/monero_sheet.dart';
import 'package:molstr/ui/widgets/molstr_qr_box.dart';

// Public encoding fixtures only. Never send funds to these addresses.
final _addresses =
    (jsonDecode(File('test/fixtures/monero_addresses.json').readAsStringSync())
            as Map)
        .cast<String, String>();
Finder get _launch =>
    find.widgetWithText(FilledButton, 'Open in Monero wallet');
Finder _copy(String label) => find.widgetWithText(OutlinedButton, label);

Future<void> _mount(
  WidgetTester tester,
  Future<bool> Function(Uri) launch, {
  ValueNotifier<int>? recipient,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() =>
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
  tester.view.physicalSize = const Size(1200, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: recipient == null
          ? MoneroSheet(
              recipientName: 'Recipient',
              moneroAddress: _addresses['standard']!,
              openWallet: launch,
            )
          : ValueListenableBuilder<int>(
              valueListenable: recipient,
              builder: (_, value, child) => MoneroSheet(
                recipientName: 'Recipient $value',
                moneroAddress:
                    _addresses[value == 0 ? 'standard' : 'integrated']!,
                openWallet: launch,
              ),
            ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _confirm(WidgetTester tester) async {
  await tester.tap(_launch);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open wallet'));
  await tester.pumpAndSettle();
}

void main() {
  for (final outcome in ['opened', 'not-confirmed', 'unknown']) {
    testWidgets('$outcome dispatch cannot be rearmed by incidental edits',
        (tester) async {
      var calls = 0;
      await _mount(tester, (_) async {
        calls++;
        if (outcome == 'unknown') throw StateError('unknown dispatch');
        return outcome == 'opened';
      });
      // Retain callbacks to simulate a late UI event without relying on a
      // disabled control being tappable after the frame has caught up.
      final edit = tester.widget<TextField>(find.byType(TextField).last);
      await _confirm(tester);
      expect(calls, 1);
      edit.controller!.text = ' ';
      edit.onChanged!(' '); // Same normalized URI as the dispatched request.
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(_launch).onPressed, isNull);
      expect(find.byType(MolStrQrBox), findsNothing);
      expect(
          tester.widget<OutlinedButton>(_copy('Copy link')).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(_copy('Copy address')).onPressed,
          isNull);
      for (final field
          in tester.widgetList<TextField>(find.byType(TextField))) {
        expect(field.enabled, isFalse);
      }
      expect(calls, 1);
    });
  }

  testWidgets('consumed dispatch remains terminal after recipient update',
      (tester) async {
    final recipient = ValueNotifier(0);
    addTearDown(recipient.dispose);
    var calls = 0;
    await _mount(tester, (_) async {
      calls++;
      return true;
    }, recipient: recipient);
    await _confirm(tester);
    recipient.value = 1;
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(_launch).onPressed, isNull);
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(calls, 1);
  });

  testWidgets('captured launch callback is inert after payment details change',
      (tester) async {
    var calls = 0;
    await _mount(tester, (_) async {
      calls++;
      return true;
    });
    final staleLaunch = tester.widget<FilledButton>(_launch).onPressed!;
    await tester.enterText(find.byType(TextField).first, '0.001');
    await tester.pumpAndSettle();
    staleLaunch();
    await tester.pumpAndSettle();
    expect(find.text('Open external Monero wallet?'), findsNothing);
    expect(calls, 0);
  });

  testWidgets('inactive-only interruption invalidates an open confirmation',
      (tester) async {
    var calls = 0;
    await _mount(tester, (_) async {
      calls++;
      return true;
    });
    await tester.tap(_launch);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open wallet'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.textContaining('context changed'), findsOneWidget);
  });

  testWidgets('suspended sheet hides QR and blocks retained callbacks',
      (tester) async {
    var calls = 0;
    await _mount(tester, (_) async {
      calls++;
      return true;
    });
    final staleLaunch = tester.widget<FilledButton>(_launch).onPressed!;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    staleLaunch();
    await tester.pumpAndSettle();
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(tester.widget<FilledButton>(_launch).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(_copy('Copy link')).onPressed, isNull);
    expect(find.text('Open external Monero wallet?'), findsNothing);
    expect(calls, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(MolStrQrBox), findsOneWidget);
    expect(tester.widget<FilledButton>(_launch).onPressed, isNotNull);
  });

  testWidgets('pending dispatch blocks a second dispatch before completion',
      (tester) async {
    final pending = Completer<bool>();
    var calls = 0;
    await _mount(tester, (_) {
      calls++;
      return pending.future;
    });
    final capturedLaunch = tester.widget<FilledButton>(_launch).onPressed!;
    await _confirm(tester);
    expect(calls, 1);
    capturedLaunch();
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.byType(MolStrQrBox), findsNothing);
    pending.complete(true);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(_launch).onPressed, isNull);
  });

  testWidgets('queued copy callbacks cannot copy a stale or consumed request',
      (tester) async {
    var calls = 0;
    await _mount(tester, (_) async {
      calls++;
      return true;
    });
    final writes = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') writes.add(call.arguments);
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final oldAddressCopy =
        tester.widget<OutlinedButton>(_copy('Copy address')).onPressed!;
    final oldLinkCopy =
        tester.widget<OutlinedButton>(_copy('Copy link')).onPressed!;
    await tester.enterText(find.byType(TextField).first, '0.001');
    await tester.pumpAndSettle();
    oldAddressCopy();
    oldLinkCopy();
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    await tester.tap(_copy('Copy link'));
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    final copied = Uri.parse((writes.single as Map)['text'] as String);
    expect(copied.path, _addresses['standard']);
    expect(copied.queryParameters['tx_amount'], '0.001');
    final currentCopy =
        tester.widget<OutlinedButton>(_copy('Copy link')).onPressed!;
    await _confirm(tester);
    currentCopy();
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect(calls, 1);
  });

  testWidgets(
      'late clipboard completion does not announce success in a consumed sheet',
      (tester) async {
    await _mount(tester, (_) async => true);
    final copied = Completer<Object?>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') return copied.future;
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(_copy('Copy link'));
    await tester.pumpAndSettle();
    await _confirm(tester);
    copied.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Payment link copied.'), findsNothing);
    expect(tester.widget<FilledButton>(_launch).onPressed, isNull);
  });

  testWidgets('cancel does not consume; a new confirmation uses current amount',
      (tester) async {
    final uris = <Uri>[];
    await _mount(tester, (uri) async {
      uris.add(uri);
      return true;
    });
    await tester.tap(_launch);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(uris, isEmpty);
    await tester.enterText(find.byType(TextField).first, '0.002');
    await tester.pumpAndSettle();
    await _confirm(tester);
    expect(uris, hasLength(1));
    expect(uris.single.queryParameters['tx_amount'], '0.002');
  });

  testWidgets('recipient update invalidates an open confirmation',
      (tester) async {
    final recipient = ValueNotifier(0);
    addTearDown(recipient.dispose);
    var calls = 0;
    await _mount(tester, (_) async {
      calls++;
      return true;
    }, recipient: recipient);
    await tester.tap(_launch);
    await tester.pumpAndSettle();
    recipient.value = 1;
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open wallet'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.textContaining('context changed'), findsOneWidget);
    expect(tester.widget<FilledButton>(_launch).onPressed, isNotNull);
  });

  testWidgets(
      'late launch completion is not attributed to an updated recipient',
      (tester) async {
    final recipient = ValueNotifier(0);
    addTearDown(recipient.dispose);
    final pending = Completer<bool>();
    await _mount(tester, (_) => pending.future, recipient: recipient);
    await _confirm(tester);
    recipient.value = 1;
    await tester.pumpAndSettle();
    pending.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('External wallet opened. Payment is not confirmed.'),
        findsNothing);
    expect(tester.widget<FilledButton>(_launch).onPressed, isNull);
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'disposing during dispatch does not retry or update disposed state',
      (tester) async {
    final pending = Completer<bool>();
    var calls = 0;
    await _mount(tester, (_) {
      calls++;
      return pending.future;
    });
    await _confirm(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.completeError(StateError('unknown after disposal'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rapid repeated callback opens only one confirmation',
      (tester) async {
    var calls = 0;
    await _mount(tester, (_) async {
      calls++;
      return true;
    });
    final launch = tester.widget<FilledButton>(_launch).onPressed!;
    launch();
    launch();
    await tester.pumpAndSettle();
    expect(find.text('Open external Monero wallet?'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.text('Open wallet'));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
}
