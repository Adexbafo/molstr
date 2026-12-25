import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/nwc_store.dart';
import 'package:molstr/features/wallet/wallet_page.dart';

final _alice = 'a' * 64;
final _bob = 'd' * 64;
String _uri(String key) => 'nostr+walletconnect://${key * 64}'
    '?relay=wss%3A%2F%2Fwallet.example&secret=${'c' * 64}';
String _uriKey(String account) => 'molstr.nwc.uri.$account';
String _modeKey(String account) => 'molstr.nwc.enc.$account';

class _Identity extends IdentityService {
  String account = _alice;
  int generation = 0;
  Completer<Identity?>? held;
  int reads = 0;
  @override
  int get mutationGeneration => generation;
  @override
  bool get isMutatingCredentials => false;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    final pending = held;
    if (pending != null) {
      held = null;
      return pending.future;
    }
    return value;
  }

  Identity get value => Identity(pubkey: account, npub: 'fixture');
}

class _Relays extends RelayService {
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      RelayQueryResult(events: const [], respondingRelays: 0);
}

class _TrackedRouting extends TorProxyService {
  _TrackedRouting({required super.preferences});
  final listeners = <VoidCallback>{};
  @override
  void addRoutingListener(VoidCallback listener) {
    listeners.add(listener);
    super.addRoutingListener(listener);
  }

  @override
  void removeRoutingListener(VoidCallback listener) {
    listeners.remove(listener);
    super.removeRoutingListener(listener);
  }
}

class _Fixture {
  _Identity identity = _Identity();
  _Relays relays = _Relays();
  final urls = <String>['wss://profile.example'];
  final stored = <String, String>{};
  final mutations = <String>[];
  Completer<NwcInfoProbeResult>? heldProbe;
  Completer<NwcResponse?>? heldInfo;
  Completer<void>? heldWrite;
  int probes = 0;
  int checks = 0;
  bool verified = false;
  NwcResponse? infoResponse;
  String probeText = 'get_info';

  void seed() {
    stored[_uriKey(_alice)] = _uri('b');
    stored[_modeKey(_alice)] = 'nip44_v2';
    stored[_uriKey(_bob)] = _uri('e');
    stored[_modeKey(_bob)] = 'nip04';
    stored['molstr.zap.nwc_attempt_journal.continuity.v3'] = 'fixture-anchor';
  }

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String?;
      if (call.method == 'read') return stored[key];
      if (call.method == 'write') {
        mutations.add('write:$key');
        if (heldWrite != null) await heldWrite!.future;
        stored[key!] = args['value'] as String;
        return null;
      }
      if (call.method == 'delete') {
        mutations.add('delete:$key');
        stored.remove(key);
        return null;
      }
      throw StateError('Unexpected storage method');
    });
  }

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WalletPage(
      identityService: identity,
      relayService: relays,
      relays: urls,
      infoProbe: (_) async {
        probes++;
        return heldProbe?.future ??
            NwcInfoProbeResult(
                verified
                    ? NwcInfoProbeStatus.found
                    : NwcInfoProbeStatus.connectionFailed,
                info: verified ? probeText : null);
      },
      getInfo: (_, __) async {
        checks++;
        return heldInfo?.future ??
            infoResponse ??
            const NwcResponse(
                requestId: 'fixture',
                success: true,
                resultType: 'get_info',
                result: {
                  'methods': ['pay_invoice']
                });
      },
    ))));
    await tester.pump();
  }
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await _pump(tester);
}

void _interrupt(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

Finder get _disconnectApproval =>
    find.widgetWithText(FilledButton, 'Disconnect');
Finder get _saveApproval =>
    find.widgetWithText(FilledButton, 'Save unverified');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture f;
  setUp(() {
    f = _Fixture()..install();
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            null);
  });

  Future<void> ready(WidgetTester tester, {bool connected = false}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    if (connected) f.seed();
    await f.mount(tester);
    await tester.pumpAndSettle();
    f.mutations.clear();
  }

  Future<void> connect(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField).first, _uri('b'));
    await _tap(tester, find.text('Connect wallet'));
  }

  testWidgets('relay path and query credentials are hidden in wallet view',
      (tester) async {
    f.seed();
    final relay =
        'wss://wallet.example/private-relay-secret?token=query-secret';
    f.stored[_uriKey(_alice)] = 'nostr+walletconnect://${'b' * 64}'
        '?relay=${Uri.encodeComponent(relay)}&secret=${'c' * 64}';
    await ready(tester);
    expect(find.textContaining('private-relay-secret'), findsNothing);
    expect(find.textContaining('query-secret'), findsNothing);
    expect(find.text('wss://wallet.example'), findsOneWidget);
  });

  for (final trigger in ['route change', 'dispose']) {
    testWidgets('pending status releases its route listener on $trigger',
        (tester) async {
      final previous = HttpOverrides.current;
      SharedPreferences.setMockInitialValues({});
      final route =
          _TrackedRouting(preferences: await SharedPreferences.getInstance())
            ..install();
      addTearDown(() {
        HttpOverrides.global = previous;
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      f.seed();
      f.heldInfo = Completer<NwcResponse?>();
      await f.mount(tester);
      await _pump(tester);
      expect(f.checks, 0);
      await _tap(tester, find.text('Check wallet status'));
      expect(f.checks, 1);
      expect(route.listeners, hasLength(1));
      if (trigger == 'route change') {
        await route.save(enabled: true, host: '127.0.0.1', port: 9);
        await _pump(tester);
        expect(find.textContaining('Wallet context changed or review expired.'),
            findsOneWidget);
      } else {
        await tester.pumpWidget(const SizedBox.shrink());
      }
      expect(route.listeners, isEmpty);
      f.heldInfo!.complete(const NwcResponse(
          requestId: 'fixture',
          success: true,
          resultType: 'get_info',
          result: {
            'methods': ['pay_invoice']
          }));
      await tester.pumpAndSettle();
      expect(f.mutations, isEmpty);
      expect(f.checks, 1);
      expect(route.listeners, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final code in ['UNAUTHORIZED', 'credential-echo']) {
    testWidgets('wallet rejection suppresses remote text for $code',
        (tester) async {
      f.infoResponse = NwcResponse(
        requestId: 'fixture',
        success: false,
        resultType: 'get_info',
        errorCode: code == 'UNAUTHORIZED' ? code : _uri('b'),
        errorMessage: 'remote echoed ${_uri('b')} and ${'c' * 64}',
      );
      await ready(tester, connected: true);
      await _tap(tester, find.text('Check wallet status'));
      expect(find.textContaining(_uri('b')), findsNothing);
      expect(find.textContaining('c' * 64), findsNothing);
      expect(find.textContaining('Wallet refused get_info'), findsOneWidget);
      expect(find.textContaining('Payment authorization is not confirmed'),
          findsOneWidget);
    });
  }

  testWidgets('unknown method strings are not displayed as wallet info',
      (tester) async {
    f.infoResponse = NwcResponse(
      requestId: 'fixture',
      success: true,
      resultType: 'get_info',
      result: {
        'methods': ['pay_invoice', _uri('b'), 'c' * 64]
      },
    );
    await ready(tester, connected: true);
    await _tap(tester, find.text('Check wallet status'));
    expect(find.textContaining(_uri('b')), findsNothing);
    expect(find.textContaining('c' * 64), findsNothing);
    expect(find.text('Methods: pay_invoice'), findsOneWidget);
    expect(find.text('Advertised — not payment authorization'), findsOneWidget);
  });

  testWidgets('signed service-info text is not echoed during a status check',
      (tester) async {
    f.verified = true;
    f.probeText = 'get_info ${_uri('b')}';
    f.heldInfo = Completer<NwcResponse?>();
    await ready(tester);
    await connect(tester);
    await _pump(tester);
    expect(f.checks, 0);
    await _tap(tester, find.text('Check wallet status'));
    expect(f.checks, 1);
    expect(find.textContaining(_uri('b')), findsNothing);
    expect(find.textContaining('Service information observed'), findsOneWidget);
    f.heldInfo!.complete(const NwcResponse(
        requestId: 'fixture',
        success: true,
        resultType: 'get_info',
        result: {
          'methods': ['pay_invoice']
        }));
    await tester.pumpAndSettle();
    expect(find.textContaining(_uri('b')), findsNothing);
  });

  for (final kind in [
    'account',
    'account-return',
    'wallet',
    'focus',
    'identity-service',
    'relay-service',
    'relays'
  ]) {
    testWidgets('disconnect approval cannot target changed $kind context',
        (tester) async {
      await ready(tester, connected: true);
      await _tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
      final queued =
          tester.widget<FilledButton>(_disconnectApproval).onPressed!;
      if (kind == 'account') {
        f.identity.account = _bob;
        f.identity.generation++;
      }
      if (kind == 'account-return') {
        f.identity.generation += 2;
      }
      if (kind == 'wallet') {
        await NwcStore().save(_alice, _uri('f'));
        f.mutations.clear();
      }
      if (kind == 'focus') _interrupt(tester);
      if (kind == 'identity-service') {
        f.identity = _Identity();
        await f.mount(tester);
      }
      if (kind == 'relay-service') {
        f.relays = _Relays();
        await f.mount(tester);
      }
      if (kind == 'relays') f.urls.add('wss://changed.example');
      final expected = Map<String, String>.from(f.stored);
      queued(); // Exercise a callback captured before retirement/rebuild.
      await _pump(tester);
      expect(f.stored, expected);
      expect(f.mutations, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final kind in [
    'account-return',
    'wallet',
    'focus',
    'identity-service',
    'relays'
  ]) {
    testWidgets('save-unverified approval rejects changed $kind context',
        (tester) async {
      await ready(tester);
      await connect(tester);
      final queued = tester.widget<FilledButton>(_saveApproval).onPressed!;
      if (kind == 'account-return') f.identity.generation += 2;
      if (kind == 'wallet') {
        await NwcStore().save(_alice, _uri('f'));
        f.mutations.clear();
      }
      if (kind == 'focus') _interrupt(tester);
      if (kind == 'identity-service') {
        f.identity = _Identity();
        await f.mount(tester);
      }
      if (kind == 'relays') f.urls.add('wss://changed.example');
      final expected = Map<String, String>.from(f.stored);
      queued();
      await _pump(tester);
      expect(f.stored, expected);
      expect(f.mutations, isEmpty);
      expect(f.checks, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('disconnect consent starts busy and cannot queue a second dialog',
      (tester) async {
    await ready(tester, connected: true);
    final queued = tester
        .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Disconnect'))
        .onPressed!;
    queued();
    queued();
    await _pump(tester);
    expect(find.text('Disconnect wallet?'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final disconnect in [false, true]) {
    testWidgets(
        'focus loss during final ${disconnect ? 'disconnect' : 'connect'} identity read prevents mutation',
        (tester) async {
      await ready(tester, connected: disconnect);
      if (disconnect) {
        await _tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
      } else {
        await connect(tester);
      }
      final held = Completer<Identity?>();
      f.identity.held = held;
      await _tap(tester, disconnect ? _disconnectApproval : _saveApproval);
      _interrupt(tester);
      final expected = Map<String, String>.from(f.stored);
      held.complete(f.identity.value);
      await _pump(tester);
      expect(f.stored, expected);
      expect(f.mutations, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'late status response cannot change replacement wallet encryption',
      (tester) async {
    await ready(tester, connected: true);
    f.heldInfo = Completer<NwcResponse?>();
    await _tap(tester, find.text('Check wallet status'));
    await NwcStore().save(_alice, _uri('f'));
    f.stored[_modeKey(_alice)] = 'nip04';
    f.mutations.clear();
    final expected = Map<String, String>.from(f.stored);
    f.heldInfo!.complete(const NwcResponse(
        requestId: 'fixture',
        success: true,
        resultType: 'get_info',
        result: {
          'methods': ['pay_invoice']
        }));
    await _pump(tester);
    expect(f.stored, expected);
    expect(f.mutations, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('verified probe cannot save after account changes away and back',
      (tester) async {
    await ready(tester);
    f.heldProbe = Completer<NwcInfoProbeResult>();
    await connect(tester);
    f.identity.generation += 2;
    f.heldProbe!.complete(
        const NwcInfoProbeResult(NwcInfoProbeStatus.found, info: 'get_info'));
    await _pump(tester);
    expect(f.stored, isEmpty);
    expect(f.mutations, isEmpty);
    expect(f.checks, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'unchanged explicit disconnect removes only reviewed account URI and mode',
      (tester) async {
    await ready(tester, connected: true);
    final expected = Map<String, String>.from(f.stored)
      ..remove(_uriKey(_alice))
      ..remove(_modeKey(_alice));
    await _tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
    await _tap(tester, _disconnectApproval);
    expect(f.stored, expected);
    expect(f.mutations,
        ['delete:${_uriKey(_alice)}', 'delete:${_modeKey(_alice)}']);
    expect(find.text('Connect wallet'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'cancelled disconnect leaves both accounts and the permanent anchor unchanged',
      (tester) async {
    await ready(tester, connected: true);
    final expected = Map<String, String>.from(f.stored);
    await _tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
    expect(find.textContaining('Account: $_alice'), findsOneWidget);
    expect(find.textContaining('c' * 64), findsNothing);
    await _tap(tester, find.text('Cancel'));
    expect(f.stored, expected);
    expect(f.mutations, isEmpty);
    expect(find.widgetWithText(OutlinedButton, 'Disconnect'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'explicit reload creates fresh consent but cannot revive old approval callbacks',
      (tester) async {
    await ready(tester);
    await connect(tester);
    final oldApproval = tester.widget<FilledButton>(_saveApproval).onPressed!;
    _interrupt(tester);
    await _pump(tester);
    expect(tester.widget<FilledButton>(_saveApproval).onPressed, isNull);
    await _tap(tester, find.text('Cancel'));
    await _tap(tester, find.text('Reload wallet context'));
    await tester.pumpAndSettle();
    expect(find.text('Connect wallet'), findsOneWidget);
    oldApproval();
    await _pump(tester);
    expect(find.text('Reload wallet context'), findsNothing);
    expect(f.stored, isEmpty);
    expect(f.mutations, isEmpty);
    await connect(tester);
    await _tap(tester, _saveApproval);
    await tester.pumpAndSettle();
    expect(f.stored[_uriKey(_alice)], _uri('b'));
    expect(find.text('Wallet configured'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('late old probe cannot retire a newly reloaded context',
      (tester) async {
    await ready(tester);
    final oldProbe = Completer<NwcInfoProbeResult>();
    f.heldProbe = oldProbe;
    await connect(tester);
    _interrupt(tester);
    await _pump(tester);
    f.heldProbe = null;
    await _tap(tester, find.text('Reload wallet context'));
    await tester.pumpAndSettle();
    oldProbe.complete(
        const NwcInfoProbeResult(NwcInfoProbeStatus.found, info: 'get_info'));
    await _pump(tester);
    expect(find.text('Connect wallet'), findsOneWidget);
    expect(find.text('Reload wallet context'), findsNothing);
    expect(f.stored, isEmpty);
    expect(f.mutations, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'mutation already admitted completes only for original account without new-context status checks',
      (tester) async {
    await ready(tester);
    f.stored[_uriKey(_bob)] = _uri('e');
    f.stored[_modeKey(_bob)] = 'nip04';
    f.stored['molstr.zap.nwc_attempt_journal.continuity.v3'] = 'fixture-anchor';
    f.verified = true;
    f.heldWrite = Completer<void>();
    await connect(tester);
    expect(f.mutations, ['write:${_uriKey(_alice)}']);
    f.identity.account = _bob;
    f.identity.generation++;
    _interrupt(tester);
    f.heldWrite!.complete();
    await _pump(tester);
    expect(f.stored, {
      _uriKey(_alice): _uri('b'),
      _modeKey(_alice): 'nip44_v2',
      _uriKey(_bob): _uri('e'),
      _modeKey(_bob): 'nip04',
      'molstr.zap.nwc_attempt_journal.continuity.v3': 'fixture-anchor',
    });
    expect(
        f.mutations, ['write:${_uriKey(_alice)}', 'write:${_modeKey(_alice)}']);
    expect(f.checks, 0);
    expect(find.text('Reload wallet context'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'late restore identity result cannot overwrite a replacement service view',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    f.seed();
    final held = Completer<Identity?>();
    f.identity.held = held;
    final oldIdentity = f.identity;
    await f.mount(tester);
    f.identity = _Identity()..account = _bob;
    await f.mount(tester);
    await _pump(tester);
    await _tap(tester, find.text('Reload wallet context'));
    await tester.pumpAndSettle();
    f.mutations.clear();
    final before = Map<String, String>.from(f.stored);
    held.complete(oldIdentity.value);
    await _pump(tester);
    expect(f.stored, before);
    expect(f.mutations, isEmpty);
    expect(find.text('Wallet configured'), findsOneWidget);
    expect(find.text('Reload wallet context'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final changed in ['secret', 'relay']) {
    testWidgets(
        'disconnect rechecks exact stored $changed even without a process fence notification',
        (tester) async {
      await ready(tester, connected: true);
      await _tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
      f.stored[_uriKey(_alice)] = changed == 'secret'
          ? _uri('b').replaceAll('c' * 64, '9' * 64)
          : _uri('b').replaceAll('wallet.example', 'replacement.example');
      final before = Map<String, String>.from(f.stored);
      await _tap(tester, _disconnectApproval);
      expect(f.stored, before);
      expect(f.mutations, isEmpty);
      expect(find.text('Reload wallet context'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final disconnect in [false, true]) {
    testWidgets(
        'final ${disconnect ? 'disconnect' : 'connect'} identity result cannot retarget another account',
        (tester) async {
      await ready(tester, connected: disconnect);
      if (disconnect) {
        await _tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
      } else {
        await connect(tester);
      }
      final held = Completer<Identity?>();
      f.identity.held = held;
      await _tap(tester, disconnect ? _disconnectApproval : _saveApproval);
      final before = Map<String, String>.from(f.stored);
      held.complete(Identity(pubkey: _bob, npub: 'fixture'));
      await _pump(tester);
      expect(f.stored, before);
      expect(f.mutations, isEmpty);
      expect(find.text('Reload wallet context'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'status is busy before its first await and rejects queued duplicate checks',
      (tester) async {
    await ready(tester, connected: true);
    f.heldInfo = Completer<NwcResponse?>();
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Check wallet status'))
        .onPressed!;
    final before = f.checks;
    queued();
    queued();
    await _pump(tester);
    expect(f.checks, before + 1);
    f.heldInfo!.complete(const NwcResponse(
        requestId: 'fixture',
        success: true,
        resultType: 'get_info',
        result: {
          'methods': ['pay_invoice']
        }));
    await _pump(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'focus loss during read-only probe prevents its later verified save',
      (tester) async {
    await ready(tester);
    f.heldProbe = Completer<NwcInfoProbeResult>();
    await connect(tester);
    _interrupt(tester);
    f.heldProbe!.complete(
        const NwcInfoProbeResult(NwcInfoProbeStatus.found, info: 'get_info'));
    await _pump(tester);
    expect(f.stored, isEmpty);
    expect(f.mutations, isEmpty);
    expect(f.checks, 0);
    expect(find.text('Reload wallet context'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
