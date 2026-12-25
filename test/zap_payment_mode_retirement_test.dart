import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/zap_provider_https.dart';
import 'package:molstr/core/payments/zap_provider_resolver.dart';
import 'package:molstr/ui/payments/connected_zap_sheet.dart';
import 'package:molstr/ui/payments/zap_sheet.dart';
import 'package:molstr/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Identity extends IdentityService {
  int reads = 0;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    throw StateError('No signer/account access authorized by this fixture');
  }
}

class _Relays extends RelayService {
  int queries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    queries++;
    throw StateError('No relay access authorized by this fixture');
  }
}

class _Lookup implements ZapProviderLookup, ZapInvoiceCallbackLookup {
  int calls = 0;
  @override
  ZapProviderLookupOperation start(Uri url) {
    calls++;
    throw StateError('No provider access authorized by this fixture');
  }

  @override
  ZapProviderLookupOperation startInvoiceCallback({
    required Uri callback,
    required int amountMsats,
    required String requestJson,
  }) {
    calls++;
    throw StateError('No invoice request authorized by this fixture');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final target = NostrEvent.fromJsonVerified(jsonDecode(
          File('test/fixtures/zap_validation/target.json').readAsStringSync())
      as Map<String, dynamic>)!;

  for (final change in [
    'recipient',
    'note',
    'relay list',
    'identity service',
    'relay service',
    'routing service',
    'in-place relay list',
  ]) {
    testWidgets('connected mode stays retired after $change replacement',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 1800);
      tester.view.devicePixelRatio = 1;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final routing = TorProxyService(preferences: prefs);
      final replacementRouting = TorProxyService(preferences: prefs);
      final identity = _Identity();
      final replacementIdentity = _Identity();
      final relays = _Relays();
      final replacementRelays = _Relays();
      final lookup = _Lookup();
      final configured = <String>['wss://relay.example'];
      final revision = ValueNotifier<int>(0);
      var storageCalls = 0;
      var launches = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(storage, (_) async {
        storageCalls++;
        throw StateError('No credential/journal access authorized');
      });
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        messenger.setMockMethodCallHandler(storage, null);
        revision.dispose();
        tester.view.reset();
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });

      await tester.pumpWidget(MaterialApp(
        theme: MolStrTheme.forPreset(MolStrPreset.paper, MolStrFont.inter),
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: revision,
            builder: (_, value, child) => ZapSheet(
              recipientName:
                  value > 0 && change == 'recipient' ? 'Other' : 'Alice',
              recipientLud16: 'alice@zaptest.example.org',
              recipientPubkeyHex: target.pubkey,
              noteEvent: value > 0 && change == 'note' ? null : target,
              relays: value > 0 && change == 'relay list'
                  ? const ['wss://replacement.example']
                  : configured,
              identityService: value > 0 && change == 'identity service'
                  ? replacementIdentity
                  : identity,
              relayService: value > 0 && change == 'relay service'
                  ? replacementRelays
                  : relays,
              torProxyService: value > 0 && change == 'routing service'
                  ? replacementRouting
                  : routing,
              discoveryLookupOverride: lookup,
              callbackLookupOverride: lookup,
              routingGenerationOverride: () => 1,
              isRouteReadyOverride: () => true,
              openWallet: (_) async {
                launches++;
                throw StateError('No wallet launch authorized');
              },
            ),
          ),
        ),
      ));
      final external =
          find.widgetWithText(FilledButton, 'Get Lightning invoice');
      final connected = find.widgetWithText(
          TextButton, 'Use guarded connected wallet instead');
      final queuedInvoice = tester.widget<FilledButton>(external).onPressed!;
      final queuedConnected = tester.widget<TextButton>(connected).onPressed!;
      await tester.ensureVisible(connected);
      await tester.tap(connected);
      await tester.pumpAndSettle();
      expect(find.byType(ConnectedZapSheet), findsOneWidget);

      // A real nested connected sheet is open. Do not grant its consent, read
      // credentials, provision a journal or issue any payment. Rebuild the
      // original external sheet while its child can still own an attempt.
      if (change == 'in-place relay list') {
        configured.add('wss://replacement.example');
      }
      revision.value++;
      await tester.pump();
      final childContext = tester.element(find.byType(ConnectedZapSheet));
      Navigator.of(childContext).pop();
      await tester.pumpAndSettle();

      expect(
          find.textContaining('Connected-wallet flow opened.'), findsOneWidget);
      expect(external, findsNothing);
      expect(connected, findsNothing);

      // Old closures from before the mode switch remain harmless, including
      // after an inactive/resumed bounce. The terminal mode is never renewed.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      queuedInvoice();
      queuedConnected();
      queuedInvoice();
      await tester.pumpAndSettle();
      expect(find.byType(ConnectedZapSheet), findsNothing);
      expect(
          find.textContaining('Connected-wallet flow opened.'), findsOneWidget);
      expect(identity.reads + replacementIdentity.reads, 0);
      expect(relays.queries + replacementRelays.queries, 0);
      expect(lookup.calls, 0);
      expect(storageCalls, 0);
      expect(launches, 0);
      expect(tester.takeException(), isNull);
    });
  }
}
