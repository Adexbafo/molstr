import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/nwc_cipher.dart';
import 'package:molstr/core/payments/nwc_store.dart';
import 'package:molstr/features/wallet/wallet_page.dart';

const _account =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _other =
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
const _uriKey = 'molstr.nwc.uri.$_account';
const _modeKey = 'molstr.nwc.enc.$_account';
const _anchorKey = 'molstr.zap.nwc_attempt_journal.continuity.v3';
const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

class _Identity extends IdentityService {
  int generation = 0;
  Completer<Identity?>? held;
  @override
  int get mutationGeneration => generation;
  @override
  bool get isMutatingCredentials => false;
  @override
  Future<Identity?> currentIdentity() async {
    final pending = held;
    held = null;
    return pending == null ? value : pending.future;
  }

  Identity get value => const Identity(pubkey: _account, npub: 'fixture');
}

class _Relays extends RelayService {
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      RelayQueryResult(events: const [], respondingRelays: 0);
}

class _Fixture {
  final identity = _Identity();
  final relay = _Relays();
  final urls = <String>['wss://profile.example'];
  final stored = <String, String>{
    _uriKey: 'nostr+walletconnect://${'b' * 64}'
        '?relay=wss%3A%2F%2Fwallet.example&secret=${'c' * 64}',
    _modeKey: 'nip04',
    'molstr.nwc.uri.$_other': 'unrelated credential preserved',
    'molstr.nwc.enc.$_other': 'nip04',
    _anchorKey: 'permanent-fixture-anchor',
  };
  final mutations = <String>[];
  final modes = <NwcEncryption>[];
  int probes = 0;
  int checks = 0;
  int balances = 0;
  Future<NwcResponse?> Function(NwcEncryption)? info;
  Completer<NwcResponse?>? heldInfo;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          return stored[key];
        case 'write':
          mutations.add('write:$key');
          stored[key!] = args['value'] as String;
          return null;
        case 'delete':
          mutations.add('delete:$key');
          stored.remove(key);
          return null;
        default:
          throw StateError('Unexpected fixture storage method');
      }
    });
  }

  Future<void> mount(WidgetTester tester, {bool hidden = false}) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: IndexedStack(
      index: hidden ? 0 : 1,
      children: [
        const Text('Home fixture'),
        WalletPage(
          identityService: identity,
          relayService: relay,
          relays: urls,
          infoProbe: (_) async {
            probes++;
            return const NwcInfoProbeResult(
                NwcInfoProbeStatus.connectionFailed);
          },
          getInfo: (_, mode) async {
            checks++;
            modes.add(mode);
            return heldInfo?.future ??
                info?.call(mode) ??
                const NwcResponse(
                    requestId: 'fixture',
                    success: true,
                    resultType: 'get_info',
                    result: {
                      'methods': ['pay_invoice']
                    });
          },
          getBalance: (_, mode) async {
            balances++;
            return const NwcResponse(
                requestId: 'fixture-balance',
                success: true,
                resultType: 'get_balance',
                result: {'balance': 42000});
          },
        )
      ],
    ))));
    await tester.pumpAndSettle();
  }
}

void _interrupt(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture f;
  setUp(() {
    f = _Fixture()..install();
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  for (final hidden in [false, true]) {
    testWidgets(
        '${hidden ? 'hidden IndexedStack' : 'visible'} restore stays local with valid credentials',
        (tester) async {
      final before = Map<String, String>.from(f.stored);
      final generation = NwcStore().mutationGeneration;
      await f.mount(tester, hidden: hidden);
      expect(f.checks, 0);
      expect(f.probes, 0);
      expect(f.mutations, isEmpty);
      expect(f.stored, before);
      expect(NwcStore().mutationGeneration, generation);
      expect(
          find.text('Wallet configured', skipOffstage: false), findsOneWidget);
      expect(find.text('Wallet connected', skipOffstage: false), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('showing hidden Wallet and remounting cannot start status checks',
      (tester) async {
    final before = Map<String, String>.from(f.stored);
    await f.mount(tester, hidden: true);
    await f.mount(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await f.mount(tester);
    expect(f.checks, 0);
    expect(f.probes, 0);
    expect(f.mutations, isEmpty);
    expect(f.stored, before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'explicit context reload restores locally without checking wallet',
      (tester) async {
    await f.mount(tester);
    f.urls.add('wss://replacement.example');
    await f.mount(tester);
    expect(find.text('Reload wallet context'), findsOneWidget);
    f.checks = 0;
    f.mutations.clear();
    final before = Map<String, String>.from(f.stored);
    await tester.tap(find.text('Reload wallet context'));
    await tester.pumpAndSettle();
    expect(f.checks, 0);
    expect(f.probes, 0);
    expect(f.mutations, isEmpty);
    expect(f.stored, before);
    expect(find.text('Wallet configured'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> check(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Check wallet status'));
    await tester.tap(find.text('Check wallet status'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  const withBalance = NwcResponse(
      requestId: 'fixture',
      success: true,
      resultType: 'get_info',
      result: {
        'methods': ['pay_invoice', 'get_balance']
      });

  testWidgets(
      'one explicit check may read balance and save the negotiated mode',
      (tester) async {
    f.info = (mode) async => mode == NwcEncryption.nip04 ? null : withBalance;
    final before = Map<String, String>.from(f.stored);
    await f.mount(tester);
    expect(f.checks, 0);
    expect(f.balances, 0);
    expect(f.mutations, isEmpty);
    expect(find.textContaining('does not check the wallet'), findsOneWidget);
    await check(tester);
    await tester.pumpAndSettle();
    expect(f.checks,
        2); // Existing two-mode compatibility behavior, explicit only.
    expect(f.modes, [NwcEncryption.nip04, NwcEncryption.nip44V2]);
    expect(f.balances, 1);
    expect(f.probes, 0);
    expect(f.mutations, ['write:$_modeKey']);
    expect(f.stored, {...before, _modeKey: 'nip44_v2'});
    expect(find.text('Wallet connected'), findsOneWidget);
    expect(find.text('Balance: 42 sats'), findsOneWidget);
    expect(find.text('Advertised — not payment authorization'), findsOneWidget);
    await tester.pump(const Duration(minutes: 3));
    expect(f.checks, 2); // No periodic status/balance refresh.
    expect(f.balances, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'duplicate callbacks cannot queue another in-flight status action',
      (tester) async {
    await f.mount(tester);
    f.heldInfo = Completer<NwcResponse?>();
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Check wallet status'))
        .onPressed!;
    queued();
    queued();
    await tester.pump();
    expect(f.checks, 1);
    expect(f.balances, 0);
    expect(f.mutations, isEmpty);
    f.heldInfo!.complete(withBalance);
    await tester.pumpAndSettle();
    expect(f.checks, 1);
    expect(f.balances, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'late response after focus loss cannot write mode or start balance',
      (tester) async {
    await f.mount(tester);
    f.heldInfo = Completer<NwcResponse?>();
    final before = Map<String, String>.from(f.stored);
    await check(tester);
    expect(f.checks, 1);
    _interrupt(tester);
    f.heldInfo!.complete(withBalance);
    await tester.pumpAndSettle();
    expect(f.mutations, isEmpty);
    expect(f.balances, 0);
    expect(f.stored, before);
    expect(find.text('Reload wallet context'), findsOneWidget);
    await tester.tap(find.text('Reload wallet context'));
    await tester.pumpAndSettle();
    expect(f.checks, 1); // Reload itself does not repeat the interrupted read.
    expect(f.mutations, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'queued old status callback cannot become consent after context reload',
      (tester) async {
    await f.mount(tester);
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Check wallet status'))
        .onPressed!;
    f.identity.generation += 2;
    queued();
    await tester.pumpAndSettle();
    expect(f.checks, 0);
    await tester.tap(find.text('Reload wallet context'));
    await tester.pumpAndSettle();
    queued();
    await tester.pumpAndSettle();
    expect(f.checks, 0);
    expect(f.mutations, isEmpty);
    await check(tester); // Only the new rendered action is admitted.
    await tester.pumpAndSettle();
    expect(f.checks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'focus loss before final identity read prevents all wallet requests',
      (tester) async {
    await f.mount(tester);
    final held = Completer<Identity?>();
    f.identity.held = held;
    final before = Map<String, String>.from(f.stored);
    await check(tester);
    expect(f.checks, 0);
    _interrupt(tester);
    held.complete(f.identity.value);
    await tester.pumpAndSettle();
    expect(f.checks, 0);
    expect(f.balances, 0);
    expect(f.mutations, isEmpty);
    expect(f.stored, before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'silent stored connection replacement is rejected before a request',
      (tester) async {
    await f.mount(tester);
    f.stored[_uriKey] = f.stored[_uriKey]!.replaceAll('c' * 64, '9' * 64);
    final before = Map<String, String>.from(f.stored);
    await check(tester);
    await tester.pumpAndSettle();
    expect(f.checks, 0);
    expect(f.balances, 0);
    expect(f.mutations, isEmpty);
    expect(f.stored, before);
    expect(find.text('Reload wallet context'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'silent replacement during get_info cannot write mode or read balance',
      (tester) async {
    await f.mount(tester);
    f.heldInfo = Completer<NwcResponse?>();
    await check(tester);
    expect(f.checks, 1);
    f.stored[_uriKey] =
        f.stored[_uriKey]!.replaceAll('wallet.example', 'replacement.example');
    final before = Map<String, String>.from(f.stored);
    f.heldInfo!.complete(withBalance);
    await tester.pumpAndSettle();
    expect(f.balances, 0);
    expect(f.mutations, isEmpty);
    expect(f.stored, before);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'wallet mutation generation retires a queued status action without traffic',
      (tester) async {
    await f.mount(tester);
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Check wallet status'))
        .onPressed!;
    await NwcStore().save(_account, f.stored[_uriKey]!);
    f.mutations.clear();
    final before = Map<String, String>.from(f.stored);
    queued();
    await tester.pumpAndSettle();
    expect(f.checks, 0);
    expect(f.balances, 0);
    expect(f.mutations, isEmpty);
    expect(f.stored, before);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
