import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_nwc_journal_continuity.dart';

class _FakeContinuityStorage implements ZapJournalContinuityStorage {
  _FakeContinuityStorage({
    this.stored,
    this.throwOnRead = false,
    this.throwOnWrite = false,
    this.staleReadback,
  });

  String? stored;
  bool throwOnRead;
  bool throwOnWrite;
  String? staleReadback;
  int readCalls = 0;
  int writeCalls = 0;

  @override
  Future<String?> readContinuityId() async {
    readCalls++;
    if (throwOnRead) {
      throw StateError('simulated keystore read failure');
    }
    return stored;
  }

  @override
  Future<void> writeContinuityId(String continuityId) async {
    writeCalls++;
    if (throwOnWrite) {
      throw StateError('simulated keystore write failure');
    }
    stored = staleReadback ?? continuityId;
  }
}

class _FakeFlutterSecureStorage extends Fake implements FlutterSecureStorage {
  final Map<String, String> values = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

void main() {
  late Directory appRoot;
  const hash =
      '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
  const wallet =
      '7777777777777777777777777777777777777777777777777777777777777777';
  const requestId =
      '1212121212121212121212121212121212121212121212121212121212121212';

  setUp(() {
    appRoot = Directory.systemTemp.createTempSync('zap-continuity-test-');
  });
  tearDown(() {
    if (appRoot.existsSync()) {
      appRoot.deleteSync(recursive: true);
    }
  });

  test('resolveCanonicalZapNwcJournalPath enforces non-symlink private path',
      () {
    expect(resolveCanonicalZapNwcJournalPath('relative/root'), isNull);
    expect(
      resolveCanonicalZapNwcJournalPath('${appRoot.path}/../escape'),
      isNull,
    );
    expect(
      resolveCanonicalZapNwcJournalPath('${appRoot.path}/bad\x00path'),
      isNull,
    );
    expect(
      resolveCanonicalZapNwcJournalPath('${appRoot.path}/missing'),
      isNull,
    );

    final resolved = resolveCanonicalZapNwcJournalPath(appRoot.path);
    expect(resolved, isNotNull);
    expect(resolved!.directoryPath, '${appRoot.path}/zap_nwc_journal');
    expect(
      resolved.databasePath,
      '${appRoot.path}/zap_nwc_journal/attempts_v3.sqlite',
    );

    final linkRoot = '${appRoot.path}/symlink-root';
    final realTarget = Directory('${appRoot.path}/real-root')..createSync();
    Link(linkRoot).createSync(realTarget.path);
    expect(resolveCanonicalZapNwcJournalPath(linkRoot), isNull);

    final subLink = Directory('${appRoot.path}/root-with-sublink')
      ..createSync();
    Link('${subLink.path}/zap_nwc_journal').createSync(realTarget.path);
    expect(resolveCanonicalZapNwcJournalPath(subLink.path), isNull);
  });

  test(
      'first-time provisioning transitions uninitialized -> ready and reopens cleanly',
      () async {
    final storage = _FakeContinuityStorage();
    final continuity = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: appRoot.path,
      continuityStorage: storage,
    );

    final before = await continuity.openExisting();
    expect(before.status, ZapNwcJournalContinuityStatus.uninitialized);
    expect(before.journal, isNull);

    final provisioned = await continuity.provisionFirstTime();
    expect(provisioned.status, ZapNwcJournalContinuityStatus.ready);
    expect(provisioned.journal, isNotNull);
    expect(storage.stored, isNotNull);
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(storage.stored!), isTrue);

    expect(
      await provisioned.journal!.reserve(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: hash,
        walletPubkey: wallet,
        requestId: requestId,
      ),
      ZapNwcJournalResult.reserved,
    );

    // Calling provisionFirstTime() again on an initialized installation fails closed.
    final secondProvision = await continuity.provisionFirstTime();
    expect(
      secondProvision.status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );
    expect(secondProvision.journal, isNull);

    final reopened = await continuity.openExisting();
    expect(reopened.status, ZapNwcJournalContinuityStatus.ready);
    final row = await reopened.journal!.lookup(
      network: ZapInvoiceNetwork.bitcoin,
      paymentHash: hash,
    );
    expect(row.status, ZapNwcJournalLookupStatus.found);
    expect(row.walletPubkey, wallet);
    expect(row.requestId, requestId);
  });

  test(
      'deleting the SQLite file after provisioning breaks continuity and refuses re-provisioning',
      () async {
    final storage = _FakeContinuityStorage();
    final continuity = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: appRoot.path,
      continuityStorage: storage,
    );
    final provisioned = await continuity.provisionFirstTime();
    expect(provisioned.status, ZapNwcJournalContinuityStatus.ready);
    final journalPath = provisioned.journal!.path;
    expect(File(journalPath).existsSync(), isTrue);

    // Delete the journal file (or its parent directory) while keystore anchor survives.
    Directory('${appRoot.path}/zap_nwc_journal').deleteSync(recursive: true);

    final afterDelete = await continuity.openExisting();
    expect(afterDelete.status, ZapNwcJournalContinuityStatus.continuityBroken);
    expect(afterDelete.journal, isNull);
    expect(File(journalPath).existsSync(), isFalse);

    // Re-provisioning is ALSO refused so no caller can silently recreate an empty DB.
    final reprovision = await continuity.provisionFirstTime();
    expect(reprovision.status, ZapNwcJournalContinuityStatus.continuityBroken);
    expect(reprovision.journal, isNull);
    expect(File(journalPath).existsSync(), isFalse);
  });

  test(
      'wiping continuity anchor while journal or legacy DB exists breaks continuity',
      () async {
    final storage = _FakeContinuityStorage();
    final continuity = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: appRoot.path,
      continuityStorage: storage,
    );
    final provisioned = await continuity.provisionFirstTime();
    expect(provisioned.status, ZapNwcJournalContinuityStatus.ready);

    // Simulate keystore wipe while the on-disk v3 journal still exists.
    storage.stored = null;
    expect(
      (await continuity.openExisting()).status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );
    expect(
      (await continuity.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );

    // Also verify legacy journal filenames block first-time provisioning when anchor is absent.
    final cleanRoot = Directory('${appRoot.path}/legacy-install')..createSync();
    final journalDir = Directory('${cleanRoot.path}/zap_nwc_journal')
      ..createSync();
    File('${journalDir.path}/attempts.sqlite').writeAsStringSync('legacy-v2');

    final legacyContinuity = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: cleanRoot.path,
      continuityStorage: _FakeContinuityStorage(),
    );
    expect(
      (await legacyContinuity.openExisting()).status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );
    expect(
      (await legacyContinuity.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );
  });

  test('swapping SQLite file with another valid v3 journal breaks continuity',
      () async {
    final rootA = Directory('${appRoot.path}/install-a')..createSync();
    final rootB = Directory('${appRoot.path}/install-b')..createSync();
    final continuityA = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: rootA.path,
      continuityStorage: _FakeContinuityStorage(),
    );
    final continuityB = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: rootB.path,
      continuityStorage: _FakeContinuityStorage(),
    );
    final readyA = await continuityA.provisionFirstTime();
    final readyB = await continuityB.provisionFirstTime();
    expect(readyA.status, ZapNwcJournalContinuityStatus.ready);
    expect(readyB.status, ZapNwcJournalContinuityStatus.ready);

    // Replace A's SQLite file with B's valid empty v3 SQLite file.
    File(readyB.journal!.path).copySync(readyA.journal!.path);

    final afterSwap = await continuityA.openExisting();
    expect(afterSwap.status, ZapNwcJournalContinuityStatus.continuityBroken);
    expect(afterSwap.journal, isNull);
  });

  test(
      'malformed anchor, storage failure, stale readback, and invalid root fail closed',
      () async {
    // Malformed anchor in keystore -> continuityBroken.
    final badAnchor = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: appRoot.path,
      continuityStorage: _FakeContinuityStorage(stored: 'not-64-hex'),
    );
    expect(
      (await badAnchor.openExisting()).status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );
    expect(
      (await badAnchor.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.continuityBroken,
    );

    // Storage read failure -> unavailable (never uninitialized).
    final readFail = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: appRoot.path,
      continuityStorage: _FakeContinuityStorage(throwOnRead: true),
    );
    expect(
      (await readFail.openExisting()).status,
      ZapNwcJournalContinuityStatus.unavailable,
    );
    expect(
      (await readFail.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.unavailable,
    );

    // Storage write failure leaves DB uncreated -> unavailable.
    final writeFailRoot = Directory('${appRoot.path}/write-fail')..createSync();
    final writeFail = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: writeFailRoot.path,
      continuityStorage: _FakeContinuityStorage(throwOnWrite: true),
    );
    expect(
      (await writeFail.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.unavailable,
    );
    expect(
      File('${writeFailRoot.path}/zap_nwc_journal/attempts_v3.sqlite')
          .existsSync(),
      isFalse,
    );

    // Readback mismatch before DB creation -> unavailable without creating DB.
    final staleRoot = Directory('${appRoot.path}/stale-readback')..createSync();
    final stale = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: staleRoot.path,
      continuityStorage: _FakeContinuityStorage(staleReadback: 'ff' * 32),
    );
    expect(
      (await stale.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.unavailable,
    );
    expect(
      File('${staleRoot.path}/zap_nwc_journal/attempts_v3.sqlite').existsSync(),
      isFalse,
    );

    // Invalid root path -> invalidPath.
    final invalidRoot = ZapNwcJournalContinuity(
      appPrivateDirectoryPath: 'not/absolute',
      continuityStorage: _FakeContinuityStorage(),
    );
    expect(
      (await invalidRoot.openExisting()).status,
      ZapNwcJournalContinuityStatus.invalidPath,
    );
    expect(
      (await invalidRoot.provisionFirstTime()).status,
      ZapNwcJournalContinuityStatus.invalidPath,
    );
  });

  test(
      'SecureZapJournalContinuityStorage delegates to FlutterSecureStorage without delete API',
      () async {
    final fakeSecure = _FakeFlutterSecureStorage();
    final wrapper = SecureZapJournalContinuityStorage(storage: fakeSecure);
    expect(await wrapper.readContinuityId(), isNull);
    const id =
        'abababababababababababababababababababababababababababababababab';
    await wrapper.writeContinuityId(id);
    expect(
      fakeSecure.values[SecureZapJournalContinuityStorage.storageKey],
      id,
    );
    expect(await wrapper.readContinuityId(), id);
  });
}
