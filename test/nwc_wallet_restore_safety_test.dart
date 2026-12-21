import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/nwc_store.dart';
import 'package:molstr/features/wallet/wallet_page.dart';

class _Identity extends IdentityService {
  _Identity(this.account);
  final Identity account;
  @override
  Future<Identity?> currentIdentity() async => account;
}

class _Relays extends RelayService {
  @override
  Future<RelayQueryResult> queryEvents(
          Map<String, dynamic> filter, List<String> relays) async =>
      RelayQueryResult(events: const [], respondingRelays: 0);
}

void main() {
  final alice = 'a' * 64;
  final bob = 'd' * 64;
  final aliceUriKey = 'molstr.nwc.uri.$alice';
  final aliceModeKey = 'molstr.nwc.enc.$alice';
  final bobUriKey = 'molstr.nwc.uri.$bob';
  final bobModeKey = 'molstr.nwc.enc.$bob';
  const malformed = 'malformed disposable NWC credential';
  final uri = 'nostr+walletconnect://${'b' * 64}'
      '?relay=wss%3A%2F%2Fwallet.example&secret=${'c' * 64}';
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late Map<String, String> stored;
  late List<String> mutations;
  late int probes;
  late int infoCalls;

  setUp(() {
    stored = {
      aliceUriKey: malformed,
      aliceModeKey: 'nip04',
      bobUriKey: uri,
      bobModeKey: 'nip04',
    };
    mutations = [];
    probes = 0;
    infoCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String?;
      if (call.method == 'read') return stored[key];
      if (call.method == 'write') {
        mutations.add('write:$key');
        stored[key!] = args['value'] as String;
        return null;
      }
      // No tested flow authorizes a deletion of any secure-storage item.
      throw StateError('Unexpected secure-storage operation: ${call.method}');
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WalletPage(
      identityService: _Identity(Identity(pubkey: alice, npub: 'fixture')),
      relayService: _Relays(),
      relays: const [],
      infoProbe: (_) async {
        probes++;
        return const NwcInfoProbeResult(NwcInfoProbeStatus.connectionFailed);
      },
      getInfo: (_, __) async {
        infoCalls++;
        throw const NwcRequestUnavailable(NwcRequestProblem.connection);
      },
    ))));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'restoring malformed NWC is unusable but retains credentials and mode',
      (tester) async {
    final before = Map<String, String>.from(stored);
    final store = NwcStore();
    final generation = store.mutationGeneration;
    await mount(tester);
    expect(find.text('Connect wallet'), findsOneWidget);
    expect(find.text('Wallet connected'), findsNothing);
    expect(find.textContaining(malformed), findsNothing);
    expect(stored, before);
    expect(mutations, isEmpty);
    expect(store.mutationGeneration, generation);
    expect(probes, 0);
    expect(infoCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'malformed configuration survives cancelled reconnect until explicit save',
      (tester) async {
    final before = Map<String, String>.from(stored);
    await mount(tester);
    await tester.enterText(find.byType(TextField).first, uri);
    await tester.ensureVisible(find.text('Connect wallet'));
    await tester.tap(find.text('Connect wallet'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Wallet not verified'), findsOneWidget);
    expect(stored, before);
    expect(mutations, isEmpty);
    expect(infoCalls, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(stored, before);
    expect(mutations, isEmpty);

    await tester.ensureVisible(find.text('Connect wallet'));
    await tester.tap(find.text('Connect wallet'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Save unverified'));
    await tester.pumpAndSettle();
    expect(stored[aliceUriKey], uri);
    expect(stored[aliceModeKey], 'nip44_v2');
    expect(stored[bobUriKey], before[bobUriKey]);
    expect(stored[bobModeKey], before[bobModeKey]);
    expect(mutations, ['write:$aliceUriKey', 'write:$aliceModeKey']);
    expect(probes, 2);
    expect(
        infoCalls, 2); // Existing read-only compatibility check, no response.
    expect(find.text('Wallet configured'), findsOneWidget);
    expect(find.text('Wallet connected'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
