import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc_cipher.dart';
import 'package:molstr/core/payments/nwc_store.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_nwc_journal_continuity.dart';
import 'package:molstr/features/wallet/zap_recovery_page.dart';

class _Identity extends IdentityService {
  int generation = 0;
  int reads = 0;
  @override
  int get mutationGeneration => generation;
  @override
  bool get isMutatingCredentials => false;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    throw StateError('Recovery must not read or require a signer');
  }
}

class _Relays extends RelayService {
  int queries = 0;
  @override
  Future<RelayQueryResult> queryEvents(
      Map<String, dynamic> filter, List<String> relays) async {
    queries++;
    throw StateError('Recovery must not query a relay');
  }
}

class _NoNetwork extends HttpOverrides {
  int clients = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    throw const SocketException('Recovery fixture forbids network');
  }
}

class _Routing extends TorProxyService {
  _Routing({required super.preferences, required this.blocker});
  final _NoNetwork blocker;
  bool installed = true;
  @override
  bool get isInstalled => installed;
  @override
  HttpOverrides get httpOverrides => blocker;
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 250; i++) {
    await tester.pump();
    if (done()) return;
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  fail('Recovery fixture did not finish its expected stage');
}

Map<String, List<int>> _files(Directory root) => {
      for (final entity in root.listSync(recursive: true, followLinks: false))
        if (entity is File)
          entity.path.substring(root.path.length): entity.readAsBytesSync(),
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final foundHash = 'a' * 64;
  final absentHash = 'd' * 64;
  final wallet = 'b' * 64;
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final stored = <String, String>{};
  final reads = <String>[];
  final writes = <String>[];
  final blocker = _NoNetwork();
  late Directory root;
  late Map<String, List<int>> originalFiles;
  late String anchor;
  late _Identity identity;
  late _Relays relays;
  late _Routing routing;
  late _Identity originalIdentity;
  late _Relays originalRelays;
  HttpOverrides? previousOverrides;
  bool fixtureSetup = true;
  bool overrideAnchor = false;
  String? anchorOverride;
  bool failRead = false;
  Completer<void>? heldRead;
  bool readEntered = false;

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('molstr-recovery-view-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationSupportDirectory') return root.path;
      throw StateError('Unexpected path request');
    });
    messenger.setMockMethodCallHandler(secure, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String;
      if (call.method == 'read') {
        reads.add(key);
        if (key != SecureZapJournalContinuityStorage.storageKey) {
          throw StateError(
              'Recovery attempted to read account/wallet credentials');
        }
        final value = overrideAnchor ? anchorOverride : stored[key];
        final gate = heldRead;
        if (gate != null) {
          heldRead = null;
          readEntered = true;
          await gate.future;
        }
        if (failRead) throw StateError('Disposable continuity read failure');
        return value;
      }
      if (call.method == 'write' &&
          (fixtureSetup || key.startsWith('molstr.nwc.enc.'))) {
        writes.add(key);
        stored[key] = args['value'] as String;
        return null;
      }
      throw StateError(
          'Recovery must not initialize, delete, reset or repair storage');
    });
    final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: root.path,
        continuityStorage: SecureZapJournalContinuityStorage());
    final opened = await continuity.provisionFirstTime();
    expect(opened.status, ZapNwcJournalContinuityStatus.ready);
    expect(
        await opened.journal!.reserve(
            network: ZapInvoiceNetwork.bitcoin,
            paymentHash: foundHash,
            walletPubkey: wallet,
            requestId: 'c' * 64),
        ZapNwcJournalResult.reserved);
    anchor = stored[SecureZapJournalContinuityStorage.storageKey]!;
    originalFiles = _files(root);
    fixtureSetup = false;
    SharedPreferences.setMockInitialValues({});
    routing = _Routing(
        preferences: await SharedPreferences.getInstance(), blocker: blocker);
    previousOverrides = HttpOverrides.current;
    routing.install();
    originalIdentity = _Identity();
    originalRelays = _Relays();
  });

  setUp(() {
    identity = originalIdentity;
    relays = originalRelays;
    identity.generation = 0;
    identity.reads = 0;
    relays.queries = 0;
    reads.clear();
    writes.clear();
    routing.installed = true;
    overrideAnchor = false;
    anchorOverride = null;
    failRead = false;
    heldRead = null;
    readEntered = false;
  });
  tearDown(() {
    expect(_files(root), originalFiles);
    expect(stored[SecureZapJournalContinuityStorage.storageKey], anchor);
    expect(identity.reads, 0);
    expect(relays.queries, 0);
    expect(blocker.clients, 0);
    expect(
        reads.every(
            (key) => key == SecureZapJournalContinuityStorage.storageKey),
        isTrue);
  });
  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(secure, null);
    messenger.setMockMethodCallHandler(paths, null);
    root.deleteSync(recursive: true);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home:
            ZapRecoveryPage(identityService: identity, relayService: relays)));
    await tester.pump();
  }

  Future<void> start(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await tester.binding.setSurfaceSize(const Size(900, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mount(tester);
  }

  Future<void> lookup(WidgetTester tester, String hash) async {
    await tester.enterText(find.byType(TextField), hash);
    await tester.ensureVisible(find.text('Read local record'));
    await tester.tap(find.text('Read local record'));
    await tester.pump();
  }

  Future<void> finished(WidgetTester tester) => _until(
      tester, () => find.byType(LinearProgressIndicator).evaluate().isEmpty);
  void interrupt(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  testWidgets('opening recovery does not read storage, credentials or network',
      (tester) async {
    await start(tester);
    expect(reads, isEmpty);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'offline signed-out recovery finds installation-wide record and labels exact hash',
      (tester) async {
    routing.installed = false;
    await start(tester);
    await lookup(tester, '  ${foundHash.toUpperCase()}  ');
    await finished(tester);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsOneWidget);
    expect(find.textContaining('Reviewed payment hash: $foundHash'),
        findsOneWidget);
    expect(find.textContaining(wallet), findsOneWidget);
    expect(find.textContaining('shared journal'), findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('found record is not proof of payment and never offers a retry',
      (tester) async {
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    expect(
        find.textContaining('NOT proof of payment or failure'), findsOneWidget);
    expect(find.textContaining('Never retry'), findsOneWidget);
    expect(find.textContaining('successfully paid'), findsNothing);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('editing hash removes previous result before another read',
      (tester) async {
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    final count = reads.length;
    await tester.enterText(find.byType(TextField), absentHash);
    await tester.pump();
    expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
    expect(find.textContaining(wallet), findsNothing);
    expect(reads.length, count);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final kind in [
    'input',
    'focus',
    'identity-generation',
    'wallet-generation',
    'identity-service',
    'relay-service'
  ]) {
    testWidgets('delayed recovery result cannot outlive $kind context',
        (tester) async {
      await start(tester);
      final gate = Completer<void>();
      heldRead = gate;
      await lookup(tester, foundHash);
      await _until(tester, () => readEntered);
      if (kind == 'input') {
        final controller =
            tester.widget<TextField>(find.byType(TextField)).controller!;
        controller.text = absentHash;
      }
      if (kind == 'focus') interrupt(tester);
      if (kind == 'identity-generation') identity.generation += 2;
      if (kind == 'wallet-generation') {
        await NwcStore().saveEncryption('e' * 64, NwcEncryption.nip04);
      }
      if (kind == 'identity-service') {
        identity = _Identity();
        await mount(tester);
      }
      if (kind == 'relay-service') {
        relays = _Relays();
        await mount(tester);
      }
      gate.complete();
      await finished(tester);
      expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
      expect(find.textContaining(wallet), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'focus interruption clears visible hash and result without changing the journal',
      (tester) async {
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    interrupt(tester);
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
    expect(find.textContaining(wallet), findsNothing);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('clear view does not clear a reservation or continuity anchor',
      (tester) async {
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    await tester.tap(find.text('Clear view'));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
    await lookup(tester, foundHash);
    await finished(tester);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('not found remains uncertain and labels the newly reviewed hash',
      (tester) async {
    await start(tester);
    await lookup(tester, absentHash);
    await finished(tester);
    expect(find.textContaining('No local record found'), findsOneWidget);
    expect(find.textContaining('not permission to retry'), findsOneWidget);
    expect(find.textContaining('Reviewed payment hash: $absentHash'),
        findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'overlong hex input is rejected rather than silently truncated to another hash',
      (tester) async {
    await start(tester);
    await lookup(tester, '${foundHash}ff');
    await finished(tester);
    expect(reads, isEmpty);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
    expect(find.textContaining('64-character'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'broken continuity is displayed without reset, repair or initialization',
      (tester) async {
    overrideAnchor = true;
    anchorOverride = 'malformed fixture anchor';
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    expect(find.textContaining('continuityBroken'), findsOneWidget);
    expect(find.textContaining('does not initialize anything'), findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'clear view during a delayed read discards completion but preserves its reservation',
      (tester) async {
    await start(tester);
    final gate = Completer<void>();
    heldRead = gate;
    await lookup(tester, foundHash);
    await _until(tester, () => readEntered);
    await tester.tap(find.text('Clear view'));
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    gate.complete();
    await finished(tester);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
    await lookup(tester, foundHash);
    await finished(tester);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('queued duplicate clicks cannot start another local read',
      (tester) async {
    await start(tester);
    await tester.enterText(find.byType(TextField), foundHash);
    final callback =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    final gate = Completer<void>();
    heldRead = gate;
    callback();
    callback();
    await _until(tester, () => readEntered);
    expect(reads.length, 1);
    gate.complete();
    await finished(tester);
    expect(reads.length, 1);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('selection changes do not invalidate an unchanged reviewed hash',
      (tester) async {
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    tester.widget<TextField>(find.byType(TextField)).controller!.selection =
        const TextSelection.collapsed(offset: 0);
    await tester.pump();
    expect(find.textContaining('PERMANENTLY RESERVED'), findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'rendered result is cleared on a changed account generation rebuild, not reattributed',
      (tester) async {
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    identity.generation += 2;
    await mount(tester);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    // A fresh lookup still recovers the original wallet: the journal is shared.
    await lookup(tester, foundHash);
    await finished(tester);
    expect(find.textContaining(wallet), findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'an old disposed lookup cannot overwrite a newly opened recovery result',
      (tester) async {
    await start(tester);
    await tester.enterText(find.byType(TextField), foundHash);
    final callback =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    final gate = Completer<void>();
    heldRead = gate;
    var oldSettled = false;
    final pending = (callback as Future<void> Function())();
    unawaited(pending.whenComplete(() => oldSettled = true));
    await _until(tester, () => readEntered);
    await tester.pumpWidget(const SizedBox.shrink());
    await mount(tester);
    await lookup(tester, absentHash);
    await finished(tester);
    expect(find.textContaining('No local record found'), findsOneWidget);
    gate.complete();
    await _until(tester, () => oldSettled);
    expect(find.textContaining('No local record found'), findsOneWidget);
    expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
    expect(find.textContaining('Reviewed payment hash: $absentHash'),
        findsOneWidget);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final stop in [
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached
  ]) {
    testWidgets('recovery privacy survives legal lifecycle path through $stop',
        (tester) async {
      await start(tester);
      await lookup(tester, foundHash);
      await finished(tester);
      final path = [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        if (stop != AppLifecycleState.hidden) AppLifecycleState.paused,
        if (stop == AppLifecycleState.detached) AppLifecycleState.detached
      ];
      for (final state in path) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      if (stop != AppLifecycleState.detached) {
        for (final state in path.reversed.skip(1)) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.textContaining('PERMANENTLY RESERVED'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty);
      expect(writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'continuity storage failure is unavailable, never a negative payment conclusion',
      (tester) async {
    failRead = true;
    await start(tester);
    await lookup(tester, foundHash);
    await finished(tester);
    expect(find.textContaining('Journal is unavailable'), findsOneWidget);
    expect(find.textContaining('No local record found'), findsNothing);
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
