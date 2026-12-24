import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/guarded_nwc_runtime.dart';
import 'package:molstr/core/payments/zap_nwc_journal_continuity.dart';
import 'package:molstr/ui/payments/connected_zap_sheet.dart';

class _Identity extends IdentityService {
  _Identity(this.account);
  final Identity account;
  int reads = 0;
  Completer<Identity?>? finalRead;
  int? holdRead;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    if (reads == holdRead) return finalRead!.future;
    return account;
  }
}

class _Relays extends RelayService {
  _Relays(this.profile);
  final NostrEvent profile;
  int queries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    queries++;
    return RelayQueryResult(events: [profile], respondingRelays: 1);
  }
}

// If a baseline regression accidentally reaches the coordinator, prohibit all
// provider/wallet/relay IO. No external hostname is contacted by these tests.
class _NoNetwork extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw const SocketException('Network forbidden by confirmation fixture');
  }
}

class _Routing extends TorProxyService {
  _Routing({required super.preferences, required this.blocker});
  final _NoNetwork blocker;
  bool installed = true;
  bool statusThrows = false;
  @override
  bool get isInstalled {
    if (statusThrows) throw StateError('Route status unavailable');
    return installed;
  }

  @override
  HttpOverrides get httpOverrides => blocker;
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 160; i++) {
    await tester.pump();
    if (done()) return;
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  fail('Fixture did not reach its expected UI stage');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  final stored = <String, String>{};
  final blocker = _NoNetwork();
  late _Identity identity;
  late _Relays relays;
  late _Routing routing;
  late NostrEvent target;
  late GuardedNwcRuntime runtime;
  HttpOverrides? previousOverrides;
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const paths = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('molstr-confirmation-ui-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(secure, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String?;
      if (call.method == 'read') return stored[key];
      if (call.method == 'write') {
        stored[key!] = args['value'] as String;
        return null;
      }
      if (call.method == 'delete') {
        throw StateError('No journal/credential resets allowed');
      }
      throw StateError('Unexpected secure-storage operation');
    });
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationSupportDirectory') return root.path;
      throw StateError('Unexpected path operation');
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    target = NostrEvent.sign(
        privateKeyHex: '2' * 64,
        kind: 1,
        content: 'disposable target',
        createdAt: 1700000000);
    final profile = NostrEvent.sign(
        privateKeyHex: '2' * 64,
        kind: 0,
        content: jsonEncode({
          'name': 'Disposable recipient',
          'lud16': 'fixture@recipient.example'
        }),
        createdAt: 1700000000);
    identity = _Identity(Identity(pubkey: 'a' * 64, npub: 'fixture'));
    relays = _Relays(profile);
    routing = _Routing(preferences: prefs, blocker: blocker);
    stored['molstr.nwc.uri.${identity.account.pubkey}'] =
        'nostr+walletconnect://${'b' * 64}?relay=wss%3A%2F%2Fwallet.example&secret=${'c' * 64}';
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = blocker;
    runtime = await GuardedNwcRuntime.obtain(
        identityService: identity, routing: routing, relayService: relays);
  });
  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(secure, null);
    messenger.setMockMethodCallHandler(paths, null);
    root.deleteSync(recursive: true);
  });
  setUp(() {
    identity.holdRead = null;
    identity.finalRead = null;
  });

  test('runtime refuses replacement relay service without resetting journal',
      () async {
    expect(
        () => GuardedNwcRuntime.obtain(
            identityService: identity,
            routing: routing,
            relayService: _Relays(relays.profile)),
        throwsStateError);
    expect(
        await GuardedNwcRuntime.obtain(
            identityService: identity, routing: routing, relayService: relays),
        same(runtime));
  });

  Future<void> start(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectedZapSheet(
                target: target,
                relays: const ['wss://relay.example'],
                identityService: identity,
                relayService: relays,
                routing: routing))));
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.ensureVisible(find.text('Review connected-wallet zap'));
    await tester.tap(find.text('Review connected-wallet zap'));
  }

  void interrupt(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  // One workflow owns one real runtime and disposable continuity journal.
  // No singleton-reset or alternate payment path is added for testing.
  testWidgets(
      'focus expiry fences consent and final reads but preserves an active attempt',
      (tester) async {
    await start(tester);
    await _until(
        tester,
        () => find
            .text('Initialize wallet-zap safety journal?')
            .evaluate()
            .isNotEmpty);
    var approve =
        find.widgetWithText(FilledButton, 'New installation: initialize');
    final queuedInitialization =
        tester.widget<FilledButton>(approve).onPressed!;
    interrupt(tester);
    queuedInitialization();
    await tester.pump();
    expect(tester.widget<FilledButton>(approve).onPressed, isNull);
    expect(stored.containsKey(SecureZapJournalContinuityStorage.storageKey),
        isFalse);
    expect(relays.queries, 0);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());

    // Fresh explicit review can still provision a genuinely new journal.
    await start(tester);
    await _until(
        tester,
        () => find
            .text('Initialize wallet-zap safety journal?')
            .evaluate()
            .isNotEmpty);
    await tester
        .tap(find.widgetWithText(FilledButton, 'New installation: initialize'));
    await _until(
        tester, () => find.text('Pay 100 sats once?').evaluate().isNotEmpty);
    expect(stored.containsKey(SecureZapJournalContinuityStorage.storageKey),
        isTrue);
    final anchor = stored[SecureZapJournalContinuityStorage.storageKey];
    approve = find.widgetWithText(FilledButton, 'Pay 100 sats once');
    final queuedPayment = tester.widget<FilledButton>(approve).onPressed!;
    final readsBeforeExpiredApproval = identity.reads;
    interrupt(tester);
    queuedPayment();
    await tester.pump();
    expect(tester.widget<FilledButton>(approve).onPressed, isNull);
    expect(identity.reads, readsBeforeExpiredApproval);
    expect(find.textContaining('One attempt in progress'), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());

    // Resume before a final account check completes cannot resurrect approval.
    await start(tester);
    await _until(
        tester, () => find.text('Pay 100 sats once?').evaluate().isNotEmpty);
    identity.holdRead = identity.reads + 1;
    identity.finalRead = Completer<Identity?>();
    await tester.tap(find.widgetWithText(FilledButton, 'Pay 100 sats once'));
    await _until(tester, () => identity.reads == identity.holdRead);
    interrupt(tester);
    identity.finalRead!.complete(identity.account);
    await _until(tester, () => find.text('Working…').evaluate().isEmpty);
    expect(find.textContaining('One attempt in progress'), findsNothing);
    expect(
        find.textContaining('Payment review expired when the app lost focus'),
        findsOneWidget);
    expect(
        tester
            .widget<CheckboxListTile>(find.byType(CheckboxListTile))
            .onChanged,
        isNull);
    expect(blocker.attempts, 0);
    await tester.pumpWidget(const SizedBox.shrink());

    // An unavailable/throwing route without a generation notification must
    // retire observed approval; restoring it cannot re-arm a queued callback.
    for (final throwsStatus in [false, true]) {
      identity.holdRead = null;
      await start(tester);
      await _until(
          tester, () => find.text('Pay 100 sats once?').evaluate().isNotEmpty);
      final queued = tester
          .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Pay 100 sats once'))
          .onPressed!;
      final reads = identity.reads;
      routing.installed = false;
      routing.statusThrows = throwsStatus;
      queued();
      await tester.pump();
      expect(find.text('Pay 100 sats once?'), findsOneWidget);
      routing.installed = true;
      routing.statusThrows = false;
      queued();
      await tester.pump();
      expect(find.text('Pay 100 sats once?'), findsOneWidget);
      expect(identity.reads, reads);
      expect(runtime.coordinator.activeAttempts, 0);
      expect(blocker.attempts, 0);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Payment review context changed'),
          findsOneWidget);
      expect(stored[SecureZapJournalContinuityStorage.storageKey], anchor);
      await tester.pumpWidget(const SizedBox.shrink());
    }

    // Hold the real coordinator at its initial identity read. Amber-style
    // inactive/resumed must not expire or cancel this already-started attempt.
    identity.holdRead = null;
    await start(tester);
    await _until(
        tester, () => find.text('Pay 100 sats once?').evaluate().isNotEmpty);
    identity.holdRead =
        identity.reads + 2; // UI recheck, then coordinator read.
    identity.finalRead = Completer<Identity?>();
    await tester.tap(find.widgetWithText(FilledButton, 'Pay 100 sats once'));
    await _until(tester, () => identity.reads == identity.holdRead);
    expect(runtime.coordinator.activeAttempts, 1);
    interrupt(tester);
    await tester.pump();
    expect(runtime.coordinator.activeAttempts, 1);
    expect(find.textContaining('One attempt in progress'), findsOneWidget);
    expect(find.textContaining('Payment review expired'), findsNothing);
    // Deliberately stop before any network/payment operation, not a real send.
    identity.finalRead!.complete(null);
    await _until(tester, () => find.text('Working…').evaluate().isEmpty);
    expect(find.textContaining('signerUnavailableOrChanged'), findsOneWidget);
    expect(runtime.coordinator.activeAttempts, 0);
    expect(
        tester
            .widget<CheckboxListTile>(find.byType(CheckboxListTile))
            .onChanged,
        isNull);
    expect(blocker.attempts, 0);
    expect(stored[SecureZapJournalContinuityStorage.storageKey], anchor);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
