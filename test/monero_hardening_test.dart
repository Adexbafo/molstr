import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:molstr/features/donate/support_molstr.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/monero.dart';
import 'package:molstr/ui/payments/monero_sheet.dart';
import 'package:molstr/ui/widgets/molstr_qr_box.dart';

final fixtures =
    (jsonDecode(File('test/fixtures/monero_addresses.json').readAsStringSync())
            as Map)
        .cast<String, String>();
// Public documentation sample. Never send funds to test fixtures.
final address = fixtures['standard']!;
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
  group('mainnet Monero address boundary', () {
    for (final type in ['standard', 'subaddress', 'integrated']) {
      test('accepts $type encoding and preserves full URI destination', () {
        final value = fixtures[type]!;
        expect(isValidMoneroAddress(value), isTrue);
        expect(isValidMoneroAddress(' \n$value\t'), isTrue);
        final uri = Uri.parse(buildMoneroUri(
            address: ' $value ',
            amountXmr: '0.001',
            description: 'review & confirm'));
        expect(uri.scheme, 'monero');
        expect(uri.path, value);
        expect(uri.queryParameters,
            {'tx_amount': '0.001', 'tx_description': 'review & confirm'});
      });
    }
    for (final key in fixtures.keys.where((key) =>
        key.startsWith('testnet_') ||
        key.startsWith('stagenet_') ||
        key.startsWith('wrong_type_') ||
        key == 'unknown_network')) {
      test('rejects checksum-valid but unsupported $key', () {
        expect(isValidMoneroAddress(fixtures[key]!), isFalse);
        expect(() => buildMoneroUri(address: fixtures[key]!),
            throwsFormatException);
      });
    }
    test('rejects every single-character mutation of official samples', () {
      for (final type in ['standard', 'integrated']) {
        final value = fixtures[type]!;
        for (var i = 0; i < value.length; i++) {
          final changed =
              value.replaceRange(i, i + 1, value[i] == '1' ? '2' : '1');
          expect(isValidMoneroAddress(changed), isFalse,
              reason: '$type offset $i');
          expect(() => buildMoneroUri(address: changed), throwsFormatException);
        }
      }
    });
    test(
        'rejects block overflow, wrong alphabet, URI injection and malformed lengths',
        () {
      final badValues = [
        '', '4', '4${'A' * 94}', '8${'A' * 94}',
        address.substring(1), '${address}1', '1' * 106, 'z' * 95,
        // Overflow in an eight-byte block and in the final five-byte block.
        '${address.substring(0, 11)}${'z' * 11}${address.substring(22)}',
        '${address.substring(0, address.length - 7)}zzzzzzz',
        '${address.substring(0, 30)}0${address.substring(31)}',
        '${address.substring(0, 30)}O${address.substring(31)}',
        '${address.substring(0, 30)}I${address.substring(31)}',
        '${address.substring(0, 30)}l${address.substring(31)}',
        '${address.substring(0, 30)}\u00e9${address.substring(31)}',
        '${address.substring(0, 30)}\n${address.substring(31)}',
        'monero:$address', '$address?tx_amount=1', '4' * 100000,
      ];
      for (final value in badValues) {
        expect(isValidMoneroAddress(value), isFalse);
        expect(() => buildMoneroUri(address: value), throwsFormatException);
      }
    });
    test('existing support destination remains checksum valid and unchanged',
        () {
      expect(isValidMoneroAddress(molstrMonero), isTrue);
    });
  });
  testWidgets(
      'support donation goes through shared review and cancellable confirmation',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
        home: const SupportMolStrPage()));
    await tester.pumpAndSettle();
    final review = find.text('Review Monero donation');
    await tester.ensureVisible(review);
    await tester.tap(review);
    await tester.pumpAndSettle();
    final sheet = tester.widget<MoneroSheet>(find.byType(MoneroSheet));
    expect(sheet.moneroAddress, molstrMonero);
    expect(sheet.initialDescription, 'MolStr Donation');
    expect(find.byType(TextField), findsNWidgets(2));
    expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'MolStr Donation');
    await tester.ensureVisible(walletButton());
    await tester.tap(walletButton());
    await tester.pumpAndSettle();
    expect(find.text('Open external Monero wallet?'), findsOneWidget);
    expect(find.textContaining(molstrMonero), findsWidgets);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Open external Monero wallet?'), findsNothing);
    expect(tester.widget<FilledButton>(walletButton()).onPressed, isNotNull);
  });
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
  for (final bad in {
    'old shape-only fixture': '4${'A' * 94}',
    'checksum typo': '${address.substring(0, 94)}1',
    'testnet': fixtures['testnet_standard']!,
    'stagenet': fixtures['stagenet_integrated']!,
  }.entries) {
    testWidgets('${bad.key} provides no QR, copy link or handoff',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await show(tester, (_) async => throw StateError('not allowed'),
          recipient: bad.value);
      expect(find.byType(MolStrQrBox), findsNothing);
      expect(tester.widget<FilledButton>(walletButton()).onPressed, isNull);
      expect(
          tester
              .widget<OutlinedButton>(
                  find.widgetWithText(OutlinedButton, 'Copy link'))
              .onPressed,
          isNull);
    });
  }
}
