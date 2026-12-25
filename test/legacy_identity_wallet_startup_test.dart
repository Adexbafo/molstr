import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/features/wallet/monero_wallet_section.dart';
import 'package:molstr/features/wallet/wallet_page.dart';

// Entirely synthetic storage/profile/transport fixtures. Never a platform wallet.
const _key = '1111111111111111111111111111111111111111111111111111111111111111';
final _nsec = Nip19.nsecFromHex(_key);
final _pubkey = IdentityService().identityFromNsec(_nsec).pubkey;
final _address =
    (jsonDecode(File('test/fixtures/monero_addresses.json').readAsStringSync())
        as Map)['standard'] as String;
const _secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
const _anchor = 'molstr.zap.nwc_attempt_journal.continuity.v3';

class _Identity extends IdentityService {
  int signs = 0;
  @override
  Future<NostrEvent> signEvent(
      {required int kind,
      required String content,
      List<List<String>> tags = const [],
      int? createdAt}) async {
    signs++;
    throw StateError('No signing authorized by startup fixture');
  }
}

class _Relays extends RelayService {
  int queries = 0;
  int publications = 0;
  Future<void> Function()? duringQuery;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays,
      {Duration timeout = const Duration(seconds: 6)}) async {
    queries++;
    await duringQuery?.call();
    return RelayQueryResult(events: [
      NostrEvent.sign(
          privateKeyHex: _key,
          kind: 0,
          content:
              jsonEncode({'name': 'Synthetic', 'monero_address': _address}),
          tags: const [],
          createdAt: 1700000000)
    ], respondingRelays: 1);
  }

  @override
  Future<Map<String, String>> publishEvent(
      NostrEvent event, List<String> relays,
      {Duration timeout = const Duration(seconds: 6),
      void Function(String relay, String result)? onRelayResult}) async {
    publications++;
    throw StateError('No publication authorized by startup fixture');
  }
}

class _Fixture {
  final identity = _Identity();
  final relays = _Relays();
  final data = <String, String>{
    'molstr.identity.nsec': _nsec,
    'molstr.nwc.uri.$_pubkey':
        'nostr+walletconnect://${'b' * 64}?relay=wss%3A%2F%2Fwallet.example&secret=${'c' * 64}',
    'molstr.nwc.enc.$_pubkey': 'nip04',
    'molstr.nwc.uri.${'d' * 64}': 'unrelated synthetic credential',
    _anchor: 'synthetic-continuity-preserve',
  };
  final mutations = <String>[];
  int probes = 0;
  int infos = 0;
  int balances = 0;
  Future<void> Function(String)? onRead;
  Future<void> Function(String)? onWrite;
  String? failWrite;
  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secure, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String;
      if (call.method == 'read') {
        final value = data[key];
        await onRead?.call(key);
        return value;
      }
      if (call.method == 'write') {
        mutations.add('write:$key');
        if (key == failWrite) {
          throw PlatformException(code: 'synthetic-write-failure');
        }
        data[key] = args['value'] as String;
        await onWrite?.call(key);
        return null;
      }
      if (call.method == 'delete') {
        mutations.add('delete:$key');
        data.remove(key);
        return null;
      }
      throw StateError('Unexpected fixture method');
    });
  }

  Widget wallet() => WalletPage(
      identityService: identity,
      relayService: relays,
      relays: const ['wss://profile.example'],
      infoProbe: (_) async {
        probes++;
        return const NwcInfoProbeResult(NwcInfoProbeStatus.connectionFailed);
      },
      getInfo: (_, __) async {
        infos++;
        throw StateError('No automatic NWC request');
      },
      getBalance: (_, __) async {
        balances++;
        throw StateError('No automatic balance');
      });
  Widget monero() => MoneroWalletSection(
      identityService: identity,
      relayService: relays,
      relays: const ['wss://profile.example']);
  void expectNoAuthorityChanges() {
    expect(probes, 0);
    expect(infos, 0);
    expect(balances, 0);
    expect(identity.signs, 0);
    expect(relays.publications, 0);
    expect(data[_anchor], 'synthetic-continuity-preserve');
    expect(data['molstr.nwc.enc.$_pubkey'], 'nip04');
    expect(mutations.any((k) => k.contains('nwc') || k.contains('continuity')),
        isFalse);
  }
}

void main() {
  late _Fixture f;
  setUp(() {
    f = _Fixture()..install();
  });
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_secure, null));
  Future<void> mount(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'legacy Wallet first mount shows stored configuration without manual reload or NWC traffic',
      (tester) async {
    await mount(tester, f.wallet());
    expect(find.text('Wallet configured'), findsOneWidget);
    expect(find.text('Reload wallet context'), findsNothing);
    expect(f.data.containsKey('molstr.identity.nsec'), isFalse);
    expect(f.data['molstr.active.pubkey'], _pubkey);
    f.expectNoAuthorityChanges();
  });

  testWidgets(
      'legacy Monero first mount loads receiving profile without manual reload',
      (tester) async {
    await mount(tester, f.monero());
    expect(find.text(_address), findsOneWidget);
    expect(find.textContaining('Could not safely load'), findsNothing);
    expect(f.relays.queries, 1);
    f.expectNoAuthorityChanges();
  });
  testWidgets('already-converted Wallet startup stays local and read-only',
      (tester) async {
    f.data.remove('molstr.identity.nsec');
    f.data.addAll({
      'molstr.accounts.list': jsonEncode([_pubkey]),
      'molstr.active.pubkey': _pubkey,
      'molstr.nsec.$_pubkey': _nsec
    });
    await mount(tester, f.wallet());
    expect(find.text('Wallet configured'), findsOneWidget);
    expect(f.mutations, isEmpty);
    f.expectNoAuthorityChanges();
  });

  testWidgets(
      'legacy Wallet storage failure never automatically retries or checks status',
      (tester) async {
    f.failWrite = 'molstr.accounts.list';
    await mount(tester, f.wallet());
    expect(find.text('Wallet configured'), findsNothing);
    final attempts = f.mutations.length;
    await tester.pump(const Duration(seconds: 30));
    expect(f.mutations.length, attempts);
    expect(f.data['molstr.identity.nsec'], _nsec);
    f.expectNoAuthorityChanges();
  });

  testWidgets(
      'legacy Monero storage failure never queries or publishes a profile',
      (tester) async {
    f.failWrite = 'molstr.accounts.list';
    await mount(tester, f.monero());
    expect(find.textContaining('Could not safely load'), findsOneWidget);
    expect(f.relays.queries, 0);
    expect(find.text(_address), findsNothing);
    f.expectNoAuthorityChanges();
  });

  testWidgets(
      'account mutation during legacy read cannot become fresh startup consent',
      (tester) async {
    var changed = false;
    final other = 'd' * 64;
    f.onRead = (key) async {
      if (key == 'molstr.identity.nsec' && !changed) {
        changed = true;
        await f.identity.switchAccount(other);
      }
    };
    await mount(tester, f.wallet());
    expect(find.text('Wallet configured'), findsNothing);
    expect(f.data['molstr.active.pubkey'], other);
    expect(f.data['molstr.identity.nsec'], _nsec);
    expect(f.mutations, ['write:molstr.active.pubkey']);
    f.expectNoAuthorityChanges();
  });

  testWidgets(
      'account mutation after initialization still invalidates Wallet configuration load',
      (tester) async {
    var changed = false;
    f.onRead = (key) async {
      if (key == 'molstr.nwc.uri.$_pubkey' && !changed) {
        changed = true;
        await f.identity.switchAccount('d' * 64);
      }
    };
    await mount(tester, f.wallet());
    expect(find.text('Wallet configured'), findsNothing);
    expect(f.data['molstr.active.pubkey'], 'd' * 64);
    f.expectNoAuthorityChanges();
  });

  testWidgets('Monero still rejects account change during profile lookup',
      (tester) async {
    f.relays.duringQuery = () async {
      await f.identity.switchAccount('d' * 64);
    };
    await mount(tester, f.monero());
    expect(find.text(_address), findsNothing);
    expect(find.textContaining('Could not safely load'), findsOneWidget);
    f.expectNoAuthorityChanges();
  });

  for (final action in ['background', 'dispose', 'replace service']) {
    testWidgets(
        '$action during local initialization cannot revive a Wallet view',
        (tester) async {
      final entered = Completer<void>();
      final release = Completer<void>();
      var held = false;
      f.onRead = (key) async {
        if (key == 'molstr.identity.nsec' && !held) {
          held = true;
          entered.complete();
          await release.future;
        }
      };
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: f.wallet())));
      for (var i = 0; i < 8 && !entered.isCompleted; i++) {
        await tester.pump();
      }
      expect(entered.isCompleted, isTrue);
      if (action == 'background') {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      } else if (action == 'dispose') {
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      } else {
        await tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: WalletPage(
                    identityService: _Identity(),
                    relayService: f.relays,
                    relays: const ['wss://profile.example']))));
      }
      release.complete();
      await tester.pumpAndSettle();
      expect(find.text('Wallet configured'), findsNothing);
      expect(tester.takeException(), isNull);
      f.expectNoAuthorityChanges();
    });
  }

  testWidgets(
      'simultaneous Wallet and Monero loads share one successful initialization',
      (tester) async {
    await mount(
        tester,
        Column(children: [
          Expanded(child: f.wallet()),
          Expanded(child: f.monero())
        ]));
    expect(find.text('Wallet configured'), findsOneWidget);
    expect(find.text(_address), findsOneWidget);
    expect(
        f.mutations.where((k) => k == 'write:molstr.accounts.list').length, 1);
    expect(
        f.mutations.where((k) => k == 'delete:molstr.identity.nsec').length, 1);
    f.expectNoAuthorityChanges();
  });
}
