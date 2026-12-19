import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/wallet/wallet_page.dart';
import 'package:molstr/core/payments/nwc.dart';

class _Identity extends IdentityService {
  _Identity(this.account);
  final Identity account;
  @override
  Future<Identity?> currentIdentity() async => account;
}

void main() {
  testWidgets(
      'unreachable wallet relay requires explicit consent to save unverified',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final stored = <String, String>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String?;
      if (call.method == 'read') return stored[key];
      if (call.method == 'write') {
        stored[key!] = args['value'] as String;
        return null;
      }
      if (call.method == 'delete') {
        stored.remove(key);
        return null;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final pubkey = 'a' * 64;
    final identity =
        _Identity(Identity(pubkey: pubkey, npub: Nip19.npubFromHex(pubkey)));
    const port = 10443;
    final disposableUri = 'nostr+walletconnect://${'b' * 64}'
        '?relay=wss%3A%2F%2F127.0.0.1%3A$port&secret=${'c' * 64}';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WalletPage(
                identityService: identity,
                relayService: RelayService(),
                relays: const [],
                infoProbe: (_) async => const NwcInfoProbeResult(
                    NwcInfoProbeStatus.connectionFailed),
                getInfo: (_, __) async => throw const NwcRequestUnavailable(
                    NwcRequestProblem.connection)))));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
          'zaps require separate explicit review and payment confirmation'),
      findsOneWidget,
    );
    expect(
      find.textContaining('read-only connection status and balance checks'),
      findsOneWidget,
    );
    expect(find.textContaining('confirm a zap'), findsNothing);
    await tester.enterText(find.byType(TextField).first, disposableUri);
    await tester.tap(find.text('Connect wallet'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Wallet not verified'), findsOneWidget);
    expect(find.textContaining('Could not establish a connection'),
        findsOneWidget);
    expect(stored, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(stored, isEmpty);
    expect(find.text('Wallet configuration was not saved.'), findsOneWidget);
    await tester.tap(find.text('Connect wallet'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Save unverified'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(stored.values, contains(disposableUri));
    expect(find.text('Wallet configured'), findsOneWidget);
    expect(find.text('Wallet connected'), findsNothing);
    expect(find.text('Not confirmed yet'), findsOneWidget);
    expect(
      find.textContaining(
          'Guarded connected-wallet zaps require explicit per-payment review'),
      findsOneWidget,
    );
    expect(
      find.textContaining('check wallet history before retrying'),
      findsOneWidget,
    );
    expect(find.textContaining('confirm a zap'), findsNothing);
  });
}
