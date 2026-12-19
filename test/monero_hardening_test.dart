import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/monero.dart';
import 'package:molstr/ui/payments/monero_sheet.dart';
import 'package:molstr/ui/widgets/molstr_qr_box.dart';

final address =
    '4${'A' * 94}'; // Shape-only fixture; not a checksum-valid address.
Finder walletButton() =>
    find.widgetWithText(FilledButton, 'Open in Monero wallet');
Future<void> show(WidgetTester tester, Future<bool> Function(Uri) launch,
    {String? recipient}) async {
  tester.view.resetPhysicalSize();
  tester.view.physicalSize = const Size(1200, 1800);
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: MoneroSheet(
              recipientName: 'Recipient',
              moneroAddress: recipient ?? address,
              openWallet: launch))));
  await tester.pumpAndSettle();
}

void main() {
  test('exact atomic amounts bounded at uint64; no rounding', () {
    expect(
        normalizeXmrAmount('18446744.073709551615'), '18446744.073709551615');
    expect(normalizeXmrAmount('0.000000000001'), '0.000000000001');
    expect(normalizeXmrAmount('1.000000000000'), '1');
    for (final bad in [
      '18446744.073709551616',
      '18446745',
      '0.0000000000001',
      '1e3',
      'NaN',
      '-1',
      '0',
      '9' * 1000
    ]) {
      expect(() => normalizeXmrAmount(bad), throwsFormatException);
    }
    expect(() => buildMoneroUri(address: address, description: 'bad\ncontrol'),
        throwsFormatException);
    final uri = Uri.parse(buildMoneroUri(
        address: address,
        amountXmr: '0.000000000001',
        description: 'hello & next=bad'));
    expect(uri.queryParameters,
        {'tx_amount': '0.000000000001', 'tx_description': 'hello & next=bad'});
  });
  testWidgets(
      'invalid amount suppresses QR/link/handoff, never address-only fallback',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var calls = 0;
    await show(tester, (_) async {
      calls++;
      return true;
    });
    expect(find.byType(MolStrQrBox), findsOneWidget);
    await tester.enterText(
        find.byType(TextField).first, '18446744.073709551616');
    await tester.pumpAndSettle();
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(tester.widget<FilledButton>(walletButton()).onPressed, isNull);
    expect(
        tester
            .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Copy link'))
            .onPressed,
        isNull);
    expect(calls, 0);
  });
  testWidgets(
      'cancel inert; confirmed dispatch consumes even when outcome unknown',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var calls = 0;
    await show(tester, (uri) async {
      calls++;
      expect(uri.path, address);
      throw StateError('unknown dispatch');
    });
    await tester.tap(walletButton());
    await tester.pumpAndSettle();
    expect(find.text('Open external Monero wallet?'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.tap(walletButton());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open wallet'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.widget<FilledButton>(walletButton()).onPressed, isNull);
    expect(find.textContaining('outcome unknown'), findsOneWidget);
  });
  testWidgets('backgrounding while confirming invalidates handoff',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var calls = 0;
    await show(tester, (_) async {
      calls++;
      return true;
    });
    await tester.tap(walletButton());
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.tap(find.text('Open wallet'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.textContaining('context changed'), findsOneWidget);
  });
  testWidgets('bad address provides no QR or payment action', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await show(tester, (_) async => throw StateError('not allowed'),
        recipient: 'bad-address');
    expect(find.byType(MolStrQrBox), findsNothing);
    expect(tester.widget<FilledButton>(walletButton()).onPressed, isNull);
  });
}
