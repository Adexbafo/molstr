import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_nwc_journal_continuity.dart';
import 'package:molstr/core/payments/zap_recovery_reader.dart';

Map<String, Object> _tree(Directory root) => {
      for (final entity in root.listSync(recursive: true, followLinks: false))
        entity.path.substring(root.path.length): entity is File
            ? entity.readAsBytesSync()
            : entity is Link
                ? 'link:${entity.targetSync()}'
                : 'directory',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hash = 'a' * 64;
  final wallet = 'b' * 64;
  final request = 'c' * 64;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late Directory root;
  late String? supportPath;
  final stored = <String, String>{};
  final mutations = <String>[];
  final reads = <String>[];
  int pathCalls = 0;
  bool fixtureSetup = false;
  bool failRead = false;

  setUp(() {
    root = Directory.systemTemp.createTempSync('molstr-read-only-recovery-');
    supportPath = root.path;
    stored.clear();
    mutations.clear();
    reads.clear();
    pathCalls = 0;
    fixtureSetup = false;
    failRead = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (call) async {
      pathCalls++;
      if (call.method == 'getApplicationSupportDirectory') return supportPath;
      throw StateError('Unexpected directory operation');
    });
    messenger.setMockMethodCallHandler(secure, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final key = args['key'] as String;
      if (call.method == 'read') {
        reads.add(key);
        if (key != SecureZapJournalContinuityStorage.storageKey) {
          throw StateError(
              'Recovery must not read signer or wallet credentials');
        }
        if (failRead) throw StateError('Disposable continuity read failure');
        return stored[key];
      }
      mutations.add(call.method);
      if (fixtureSetup && call.method == 'write') {
        stored[key] = args['value'] as String;
        return null;
      }
      throw StateError('Read-only recovery attempted a storage mutation');
    });
  });

  tearDown(() {
    expect(mutations, isEmpty);
    expect(
        reads.every(
            (key) => key == SecureZapJournalContinuityStorage.storageKey),
        isTrue);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(secure, null);
    root.deleteSync(recursive: true);
  });

  Future<void> provision({bool reserve = false}) async {
    // Explicit disposable fixture provisioning, never called by the reader.
    fixtureSetup = true;
    final continuity = ZapNwcJournalContinuity(
        appPrivateDirectoryPath: root.path,
        continuityStorage: SecureZapJournalContinuityStorage());
    final opened = await continuity.provisionFirstTime();
    expect(opened.status, ZapNwcJournalContinuityStatus.ready);
    if (reserve) {
      expect(
          await opened.journal!.reserve(
              network: ZapInvoiceNetwork.bitcoin,
              paymentHash: hash,
              walletPubkey: wallet,
              requestId: request),
          ZapNwcJournalResult.reserved);
    }
    fixtureSetup = false;
    mutations.clear();
    reads.clear();
    pathCalls = 0;
  }

  for (final input in [
    '',
    ' ',
    'a' * 63,
    'a' * 65,
    'g' * 64,
    'lnbc-invalid-fixture',
    'nostr+walletconnect://invalid-fixture'
  ]) {
    test(
        'invalid payment-hash form ${input.length} ${input.isEmpty ? 'empty' : input.substring(0, 1)} is rejected before storage access',
        () async {
      expect(await readLocalZapRecoveryRecord(input), isNull);
      expect(pathCalls, 0);
      expect(reads, isEmpty);
      expect(root.listSync(), isEmpty);
    });
  }

  test(
      'new installation stays uninitialized without creating journal directories or an anchor',
      () async {
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.paymentHash, hash);
    expect(
        result.continuityStatus, ZapNwcJournalContinuityStatus.uninitialized);
    expect(result.lookup, isNull);
    expect(root.listSync(), isEmpty);
    expect(stored, isEmpty);
  });

  test('anchor without a journal remains broken and is not recreated',
      () async {
    stored[SecureZapJournalContinuityStorage.storageKey] = 'e' * 64;
    final before = Map<String, String>.from(stored);
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.continuityStatus,
        ZapNwcJournalContinuityStatus.continuityBroken);
    expect(result.lookup, isNull);
    expect(root.listSync(), isEmpty);
    expect(stored, before);
  });

  test('orphan journal without its anchor is not adopted or repaired',
      () async {
    await provision(reserve: true);
    stored.remove(SecureZapJournalContinuityStorage.storageKey);
    final before = _tree(root);
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.continuityStatus,
        ZapNwcJournalContinuityStatus.continuityBroken);
    expect(result.lookup, isNull);
    expect(_tree(root), before);
    expect(stored, isEmpty);
  });

  test(
      'mismatched continuity anchor cannot disclose a row or repair stored state',
      () async {
    await provision(reserve: true);
    stored[SecureZapJournalContinuityStorage.storageKey] = 'f' * 64;
    final before = _tree(root);
    final beforeStored = Map<String, String>.from(stored);
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.continuityStatus,
        ZapNwcJournalContinuityStatus.continuityBroken);
    expect(result.lookup, isNull);
    expect(_tree(root), before);
    expect(stored, beforeStored);
  });

  test('malformed continuity fails closed without writes', () async {
    stored[SecureZapJournalContinuityStorage.storageKey] =
        'invalid fixture anchor';
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.continuityStatus,
        ZapNwcJournalContinuityStatus.continuityBroken);
    expect(result.lookup, isNull);
    expect(root.listSync(), isEmpty);
    expect(stored[SecureZapJournalContinuityStorage.storageKey],
        'invalid fixture anchor');
  });

  test('secure-storage failure reports unavailable and preserves the journal',
      () async {
    await provision(reserve: true);
    final before = _tree(root);
    final beforeStored = Map<String, String>.from(stored);
    failRead = true;
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.continuityStatus, ZapNwcJournalContinuityStatus.unavailable);
    expect(result.lookup, isNull);
    expect(_tree(root), before);
    expect(stored, beforeStored);
  });

  test(
      'missing private-directory provider reports unavailable without touching storage',
      () async {
    supportPath = null;
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.continuityStatus, ZapNwcJournalContinuityStatus.unavailable);
    expect(result.lookup, isNull);
    expect(reads, isEmpty);
    expect(root.listSync(), isEmpty);
  });

  test('symlinked private root remains invalid without touching its target',
      () async {
    final target = Directory('${root.path}/real-private-root')..createSync();
    final link = Link('${root.path}/linked-root')..createSync(target.path);
    supportPath = link.path;
    final before = _tree(root);
    final result = await readLocalZapRecoveryRecord(hash);
    expect(result!.continuityStatus, ZapNwcJournalContinuityStatus.invalidPath);
    expect(result.lookup, isNull);
    expect(_tree(root), before);
  });

  test(
      'found snapshot binds normalized hash, original wallet and request without changing a byte',
      () async {
    await provision(reserve: true);
    final before = _tree(root);
    final beforeStored = Map<String, String>.from(stored);
    for (var i = 0; i < 3; i++) {
      final result =
          await readLocalZapRecoveryRecord('  ${hash.toUpperCase()}  ');
      expect(result!.paymentHash, hash);
      expect(result.continuityStatus, ZapNwcJournalContinuityStatus.ready);
      expect(result.lookup!.status, ZapNwcJournalLookupStatus.found);
      expect(result.lookup!.walletPubkey, wallet);
      expect(result.lookup!.requestId, request);
      expect(_tree(root), before);
      expect(stored, beforeStored);
    }
  });

  test(
      'absent row returns a hash-bound not-found snapshot without initialization or mutation',
      () async {
    await provision(reserve: true);
    final before = _tree(root);
    final result = await readLocalZapRecoveryRecord('d' * 64);
    expect(result!.paymentHash, 'd' * 64);
    expect(result.continuityStatus, ZapNwcJournalContinuityStatus.ready);
    expect(result.lookup!.status, ZapNwcJournalLookupStatus.notFound);
    expect(result.lookup!.walletPubkey, isNull);
    expect(_tree(root), before);
  });
}
