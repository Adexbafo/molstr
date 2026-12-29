// Owner-reported host acceptance: 20/20 PASS; see
// ../docs/configured-wallet-gap-acceptance-8e44c866.md for evidence and limits.
// Comment-only header revision; executable test content is unchanged.
// Executed-original and revised-file hashes are recorded in that document.
// Synthetic callback/storage boundaries only; no transport/crypto exercise.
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
const _canary = 'WALLET_GAP_SYNTHETIC_CANARY';
const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

class _Identity extends IdentityService {
  String account = _account;
  int generation = 0;
  @override
  int get mutationGeneration => generation;
  @override
  bool get isMutatingCredentials => false;
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: account, npub: 'gap-fixture');
}

class _Relays extends RelayService {
  int unexpectedQueries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    unexpectedQueries++;
    throw StateError('Unexpected relay query in callback-only fixture');
  }
}

class _Fixture {
  final identity = _Identity();
  final relay = _Relays();
  final urls = <String>['wss://profile.example'];
  final stored = <String, String>{
    _uriKey: 'nostr+walletconnect://${'b' * 64}'
        '?relay=wss%3A%2F%2Fwallet.example&secret=${'c' * 64}',
    _modeKey: 'nip04',
    'molstr.nwc.uri.$_other': 'nostr+walletconnect://${'e' * 64}'
        '?relay=wss%3A%2F%2Fother-wallet.example&secret=${'f' * 64}',
    'molstr.nwc.enc.$_other': 'nip04',
    'molstr.zap.nwc_attempt_journal.continuity.v3': 'synthetic-anchor',
  };
  final mutations = <String>[];
  final unexpectedStorage = <String>[];
  final infoModes = <NwcEncryption>[];
  final balanceModes = <NwcEncryption>[];
  int probes = 0;
  Future<NwcResponse?> Function(NwcEncryption)? info;
  Future<NwcResponse?> Function(NwcEncryption)? balance;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      if (!const ['read', 'write', 'delete'].contains(call.method)) {
        unexpectedStorage.add(call.method);
        throw StateError('Unexpected fixture storage method');
      }
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String;
      switch (call.method) {
        case 'read':
          return stored[key];
        case 'write':
          mutations.add('write:$key');
          stored[key] = args['value'] as String;
          return null;
        case 'delete':
          mutations.add('delete:$key');
          stored.remove(key);
          return null;
        default:
          throw StateError('Unreachable fixture method');
      }
    });
  }

  Future<void> mount(WidgetTester tester, {bool hidden = false}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: IndexedStack(index: hidden ? 0 : 1, children: [
          const Text('Home fixture'),
          WalletPage(
            identityService: identity,
            relayService: relay,
            relays: urls,
            infoProbe: (_) async {
              probes++;
              throw StateError('Unexpected probe in configured fixture');
            },
            getInfo: (_, mode) async {
              infoModes.add(mode);
              if (info == null) throw StateError('Unscripted info callback');
              return info!(mode);
            },
            getBalance: (_, mode) async {
              balanceModes.add(mode);
              if (balance == null) {
                throw StateError('Unscripted balance callback');
              }
              return balance!(mode);
            },
          ),
        ]),
      ),
    ));
    await _settle(tester);
  }

  void expectState(Map<String, String> before, int generation,
      {List<NwcEncryption> infos = const [],
      List<NwcEncryption> balances = const [],
      String? savedMode}) {
    expect(probes, 0);
    expect(relay.unexpectedQueries, 0);
    expect(unexpectedStorage, isEmpty);
    expect(infoModes, infos);
    expect(balanceModes, balances);
    expect(mutations, savedMode == null ? <String>[] : ['write:$_modeKey']);
    expect(stored, savedMode == null ? before : {...before, _modeKey: savedMode});
    expect(NwcStore().mutationGeneration,
        generation + (savedMode == null ? 0 : 2));
  }
}

// Bounded settling: no unbounded polling or actual 3-minute wait.
Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle(const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
}

Future<void> _check(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Check wallet status'));
  await tester.tap(find.text('Check wallet status'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void _ready() {
  expect(find.text('Checking…'), findsNothing);
  expect(
      (find.widgetWithText(FilledButton, 'Check wallet status')
              .evaluate()
              .single
              .widget as FilledButton)
          .onPressed,
      isNotNull);
}

void _noBalance() {
  expect(find.textContaining('Balance:', skipOffstage: false), findsNothing);
}

void _noCanary(WidgetTester tester) {
  // Include offstage Text and SelectableText, not only visible find.text.
  for (final element in find.byType(Text, skipOffstage: false).evaluate()) {
    final text = element.widget as Text;
    expect(text.data ?? text.textSpan?.toPlainText() ?? '',
        isNot(contains(_canary)));
  }
  for (final element
      in find.byType(SelectableText, skipOffstage: false).evaluate()) {
    final text = element.widget as SelectableText;
    expect(text.data ?? text.textSpan?.toPlainText() ?? '',
        isNot(contains(_canary)));
  }
  expect(tester.takeException(), isNull);
}

const _noBalanceInfo = NwcResponse(
  requestId: 'gap-info',
  success: true,
  resultType: 'get_info',
  result: {'methods': ['get_info']},
);
const _withBalanceInfo = NwcResponse(
  requestId: 'gap-info',
  success: true,
  resultType: 'get_info',
  result: {'methods': ['get_balance']},
);
const _refusal = NwcResponse(
  requestId: 'gap-refusal',
  success: false,
  resultType: 'get_info',
  errorCode: _canary,
  errorMessage: 'remote $_canary',
);

Future<NwcResponse?> _failure(String kind) async {
  switch (kind) {
    case 'null':
      return null;
    case 'throw':
      throw StateError(_canary);
    case 'timeout':
      // Synthetic exception only: does NOT establish real transport timeout.
      throw TimeoutException(_canary);
    case 'refusal':
      return const NwcResponse(
        requestId: 'gap-balance-refusal',
        success: false,
        resultType: 'get_balance',
        errorCode: _canary,
        errorMessage: _canary,
      );
    default:
      throw ArgumentError('Unknown fixture outcome');
  }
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
    testWidgets('wallet-gap-v1/L4/${hidden ? 'hidden' : 'visible'}-idle',
        (tester) async {
      final before = Map<String, String>.from(f.stored);
      final generation = NwcStore().mutationGeneration;
      await f.mount(tester, hidden: hidden);
      await tester.pump(const Duration(minutes: 3));
      f.expectState(before, generation);
      expect(find.text('Wallet configured', skipOffstage: false), findsOneWidget);
      expect(find.text('Wallet connected', skipOffstage: false), findsNothing);
      _noBalance();
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      f.expectState(before, generation);
      expect(tester.takeException(), isNull);
    });
  }

  for (final mode in [NwcEncryption.nip04, NwcEncryption.nip44V2]) {
    final saved = mode == NwcEncryption.nip04 ? 'nip04' : 'nip44_v2';
    testWidgets('wallet-gap-v1/S8/direct-$saved-no-balance', (tester) async {
      f.stored[_modeKey] = saved;
      f.info = (_) async => _noBalanceInfo;
      final before = Map<String, String>.from(f.stored);
      final generation = NwcStore().mutationGeneration;
      await f.mount(tester);
      f.expectState(before, generation);
      await _check(tester);
      await _settle(tester);
      f.expectState(before, generation, infos: [mode], savedMode: saved);
      expect(find.text('Wallet connected'), findsOneWidget);
      expect(find.text('Not confirmed yet'), findsOneWidget);
      expect(find.text('Advertised — not payment authorization'), findsNothing);
      _noBalance();
      _ready();
      await tester.pump(const Duration(minutes: 3));
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      f.expectState(before, generation, infos: [mode], savedMode: saved);
      expect(tester.takeException(), isNull);
    });

    testWidgets('wallet-gap-v1/S9/refusal-$saved', (tester) async {
      f.stored[_modeKey] = saved;
      f.info = (_) async => _refusal;
      final before = Map<String, String>.from(f.stored);
      final generation = NwcStore().mutationGeneration;
      await f.mount(tester);
      f.expectState(before, generation);
      await _check(tester);
      await _settle(tester);
      f.expectState(before, generation, infos: [mode], savedMode: saved);
      expect(find.textContaining('Wallet refused get_info.'), findsOneWidget);
      expect(find.text('Wallet configured'), findsOneWidget);
      expect(find.text('Wallet connected'), findsNothing);
      expect(find.text('Not confirmed yet'), findsOneWidget);
      _noBalance();
      _ready();
      _noCanary(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      f.expectState(before, generation, infos: [mode], savedMode: saved);
    });
  }

  for (final kind in ['null', 'throw', 'timeout', 'mixed']) {
    testWidgets('wallet-gap-v1/S9/info-failure-$kind', (tester) async {
      f.info = (mode) => _failure(kind == 'mixed'
          ? (mode == NwcEncryption.nip04 ? 'null' : 'throw')
          : kind);
      final before = Map<String, String>.from(f.stored);
      final generation = NwcStore().mutationGeneration;
      await f.mount(tester);
      f.expectState(before, generation);
      await _check(tester);
      await _settle(tester);
      f.expectState(before, generation,
          infos: [NwcEncryption.nip04, NwcEncryption.nip44V2]);
      expect(find.textContaining('Wallet status is unconfirmed.'),
          kind == 'null' || kind == 'mixed' ? findsOneWidget : findsNothing);
      if (kind == 'throw' || kind == 'timeout') {
        expect(find.textContaining('Could not confirm wallet status.'),
            findsOneWidget);
      }
      expect(find.text('Wallet configured'), findsOneWidget);
      expect(find.text('Wallet connected'), findsNothing);
      expect(find.text('Not confirmed yet'), findsOneWidget);
      _noBalance();
      _ready();
      _noCanary(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      f.expectState(before, generation,
          infos: [NwcEncryption.nip04, NwcEncryption.nip44V2]);
    });
  }

  for (final kind in ['null', 'refusal', 'throw', 'timeout']) {
    testWidgets('wallet-gap-v1/S9/balance-failure-$kind', (tester) async {
      f.info = (_) async => _withBalanceInfo;
      f.balance = (_) => _failure(kind);
      final before = Map<String, String>.from(f.stored);
      final generation = NwcStore().mutationGeneration;
      await f.mount(tester);
      f.expectState(before, generation);
      await _check(tester);
      await _settle(tester);
      f.expectState(before, generation, infos: [NwcEncryption.nip04],
          balances: [NwcEncryption.nip04], savedMode: 'nip04');
      // get_info succeeded; absence of a usable balance is not invented zero.
      expect(find.text('Wallet connected'), findsOneWidget);
      expect(find.text('Not confirmed yet'), findsOneWidget);
      _noBalance();
      _ready();
      _noCanary(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      f.expectState(before, generation, infos: [NwcEncryption.nip04],
          balances: [NwcEncryption.nip04], savedMode: 'nip04');
    });
  }

  testWidgets('wallet-gap-v1/S10/relay-path-query-redaction', (tester) async {
    final endpoint = 'wss://wallet.example/$_canary?token=$_canary';
    f.stored[_uriKey] = 'nostr+walletconnect://${'b' * 64}'
        '?relay=${Uri.encodeComponent(endpoint)}&secret=${'c' * 64}';
    final before = Map<String, String>.from(f.stored);
    final generation = NwcStore().mutationGeneration;
    await f.mount(tester);
    f.expectState(before, generation);
    expect(find.text('wss://wallet.example'), findsOneWidget);
    _noCanary(tester);
    _noBalance();
    _ready();
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    f.expectState(before, generation);
  });

  testWidgets('wallet-gap-v1/S10/method-text-redaction', (tester) async {
    f.info = (_) async => const NwcResponse(
      requestId: 'gap-methods',
      success: true,
      resultType: 'get_info',
      result: {
        'methods': ['get_info', _canary],
        'alias': _canary,
        'message': _canary,
      },
    );
    final before = Map<String, String>.from(f.stored);
    final generation = NwcStore().mutationGeneration;
    await f.mount(tester);
    f.expectState(before, generation);
    await _check(tester);
    await _settle(tester);
    f.expectState(before, generation,
        infos: [NwcEncryption.nip04], savedMode: 'nip04');
    expect(find.text('Wallet connected'), findsOneWidget);
    expect(find.text('Methods: get_info'), findsOneWidget);
    expect(find.text('Not confirmed yet'), findsOneWidget);
    _noCanary(tester);
    _noBalance();
    _ready();
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
    f.expectState(before, generation,
        infos: [NwcEncryption.nip04], savedMode: 'nip04');
  });

  for (final change in ['identity', 'generation', 'relays', 'dispose']) {
    testWidgets('wallet-gap-v1/S10/pending-$change', (tester) async {
      final held = Completer<NwcResponse?>();
      f.info = (_) => held.future;
      // If stale continuation reaches this hook, count it but never use transport.
      f.balance = (_) async => const NwcResponse(
        requestId: 'gap-balance', success: true, resultType: 'get_balance',
        result: {'balance': 42000},
      );
      final before = Map<String, String>.from(f.stored);
      final generation = NwcStore().mutationGeneration;
      addTearDown(() {
        if (!held.isCompleted) held.complete(null);
      });
      await f.mount(tester);
      f.expectState(before, generation);
      await _check(tester);
      f.expectState(before, generation, infos: [NwcEncryption.nip04]);
      if (change == 'identity') {
        // Silent account replacement, without a generation notification.
        f.identity.account = _other;
      } else if (change == 'generation') {
        f.identity.generation += 2;
      } else if (change == 'relays') {
        f.urls.add('wss://replacement.example');
        await f.mount(tester);
      } else {
        await tester.pumpWidget(const SizedBox.shrink());
        await _settle(tester);
        // Replace before releasing the old response to check the new view too.
        await f.mount(tester);
      }
      held.complete(_withBalanceInfo);
      await _settle(tester);
      f.expectState(before, generation, infos: [NwcEncryption.nip04]);
      expect(find.text('Wallet connected'), findsNothing);
      _noBalance();
      if (change == 'dispose') {
        expect(find.text('Wallet configured'), findsOneWidget);
        expect(find.text('Reload wallet context'), findsNothing);
      } else {
        expect(find.text('Reload wallet context'), findsOneWidget);
        // Retired context reload remains local; it is not a status retry.
        await tester.tap(find.text('Reload wallet context'));
        await _settle(tester);
        expect(find.text('Wallet configured'), findsOneWidget);
      }
      _ready();
      _noCanary(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      f.expectState(before, generation, infos: [NwcEncryption.nip04]);
    });
  }
}
