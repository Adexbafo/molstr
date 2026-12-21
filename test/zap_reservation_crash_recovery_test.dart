import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';

import 'support/zap_recovery_observation.dart';

const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
const _walletPubkey =
    '9999999999999999999999999999999999999999999999999999999999999999';
const _otherWalletPubkey =
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
const _requestId =
    '1212121212121212121212121212121212121212121212121212121212121212';
const _continuityId =
    '5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a';

void main() {
  for (final mode in [
    'before-reservation',
    'during-reservation',
    'after-reservation',
    'subscribed',
    'published',
    'response',
  ]) {
    test('SIGKILL at $mode preserves conservative recovery', () async {
      final temp = Directory.systemTemp.createTempSync('zap-recovery-');
      final path = '${temp.path}/journal.sqlite';
      final journal = ZapNwcAttemptJournal(path, continuityId: _continuityId);
      expect(await journal.initializeNew(), ZapNwcJournalResult.created);
      final ready = Completer<void>();
      final outputClosed = Completer<void>();
      var fakeEvents = 0;
      Process? child;
      StreamSubscription<String>? output;
      try {
        // The worker spawns no processes. It uses direct SQL and its own toy
        // loopback relay; it does not exercise the real NWC transport.
        child = await Process.start('dart', [
          'test/support/zap_reservation_crash_worker.dart',
          path,
          mode,
        ]);
        output = child.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((line) {
          if (line == 'ZAP_RECOVERY_FAKE_EVENT') fakeEvents++;
          if (line == 'ZAP_RECOVERY_READY:$mode' && !ready.isCompleted) {
            ready.complete();
          }
        }, onDone: () {
          if (!outputClosed.isCompleted) outputClosed.complete();
        });
        // The worker receives no wallet data. Drain stderr to avoid pipe stalls.
        unawaited(child.stderr.drain<void>());
        final exited = child.exitCode.then<void>((code) {
          if (!ready.isCompleted) {
            throw StateError('Worker exited before checkpoint ($code).');
          }
        });
        await Future.any([ready.future, exited])
            .timeout(const Duration(seconds: 30));
        // READY must mark a stable crash boundary, not race normal VM exit.
        final prematureExit = await child.exitCode
            .then<int?>((code) => code)
            .timeout(const Duration(milliseconds: 100), onTimeout: () => null);
        expect(prematureExit, isNull,
            reason: 'Worker must remain alive until the parent sends SIGKILL.');
        expect(child.kill(ProcessSignal.sigkill), isTrue);
        final exitCode =
            await child.exitCode.timeout(const Duration(seconds: 15));
        expect(exitCode, isNot(0), reason: 'Worker must not exit normally.');
        await outputClosed.future.timeout(const Duration(seconds: 15));
        final reopened =
            ZapNwcAttemptJournal(path, continuityId: _continuityId);
        final found = await reopened.lookup(
          network: ZapInvoiceNetwork.bitcoin,
          paymentHash: _hash,
        );
        final committed =
            mode != 'before-reservation' && mode != 'during-reservation';
        expect(
          found.status,
          committed
              ? ZapNwcJournalLookupStatus.found
              : ZapNwcJournalLookupStatus.notFound,
        );
        expect(observeRecovery(found), TestRecoveryObservation.unknown);
        if (committed) {
          expect(found.walletPubkey, _walletPubkey);
          expect(found.matchesWallet(_walletPubkey), isTrue);
          expect(found.matchesWallet(_otherWalletPubkey), isFalse);
          expect(found.requestId, _requestId);
          // A duplicate is refused locally for both the same wallet and any
          // switched wallet. No transport or payment retry occurs.
          for (final probeWallet in [_walletPubkey, _otherWalletPubkey]) {
            expect(
              await reopened.reserve(
                network: ZapInvoiceNetwork.bitcoin,
                paymentHash: _hash,
                walletPubkey: probeWallet,
                requestId: '34' * 32,
              ),
              ZapNwcJournalResult.duplicate,
            );
          }
        }
        expect(fakeEvents, mode == 'published' || mode == 'response' ? 1 : 0);
      } finally {
        if (child != null) {
          child.kill(ProcessSignal.sigkill);
          await child.exitCode
              .timeout(const Duration(seconds: 15), onTimeout: () => -1);
        }
        await output?.cancel();
        temp.deleteSync(recursive: true);
      }
    }, skip: !Platform.isLinux, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('v2 database or corrupted metadata fails closed as unavailable',
      () async {
    final temp = Directory.systemTemp.createTempSync('zap-legacy-v2-');
    try {
      final path = '${temp.path}/journal.sqlite';
      final db = zapSqlite.open(path);
      db.execute('PRAGMA application_id = 1297758032');
      db.execute('PRAGMA user_version = 2');
      db.execute(
        'CREATE TABLE attempts (key TEXT PRIMARY KEY NOT NULL, request_id TEXT) WITHOUT ROWID',
      );
      db.execute(
        'INSERT INTO attempts (key, request_id) VALUES (?, NULL)',
        ['bitcoin:$_hash'],
      );
      db.dispose();
      final store = ZapNwcAttemptJournal(path, continuityId: _continuityId);
      final found = await store.lookup(
        network: ZapInvoiceNetwork.bitcoin,
        paymentHash: _hash,
      );
      expect(found.status, ZapNwcJournalLookupStatus.unavailable);
      expect(observeRecovery(found), TestRecoveryObservation.unavailable);
      expect(
        await store.reserve(
          network: ZapInvoiceNetwork.bitcoin,
          paymentHash: 'ee' * 32,
          walletPubkey: _walletPubkey,
          requestId: '45' * 32,
        ),
        ZapNwcJournalResult.unavailable,
      );
    } finally {
      temp.deleteSync(recursive: true);
    }
  });

  test('older valid backup hides a reservation and must not authorize retry',
      () async {
    final temp = Directory.systemTemp.createTempSync('zap-rollback-');
    try {
      final path = '${temp.path}/journal.sqlite';
      final backup = '${temp.path}/older.sqlite';
      final store = ZapNwcAttemptJournal(path, continuityId: _continuityId);
      expect(await store.initializeNew(), ZapNwcJournalResult.created);
      File(path).copySync(backup);
      expect(
        await store.reserve(
          network: ZapInvoiceNetwork.bitcoin,
          paymentHash: _hash,
          walletPubkey: _walletPubkey,
          requestId: _requestId,
        ),
        ZapNwcJournalResult.reserved,
      );
      // Only a disposable test database is replaced. Restoring an older valid
      // snapshot of the SAME database (matching continuity_id) cannot reveal
      // that the reservation existed in a later database state.
      File(backup).copySync(path);
      final found = await ZapNwcAttemptJournal(
        path,
        continuityId: _continuityId,
      ).lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash);
      expect(found.status, ZapNwcJournalLookupStatus.notFound);
      expect(observeRecovery(found), TestRecoveryObservation.unknown);
    } finally {
      temp.deleteSync(recursive: true);
    }
  });

  test('missing database remains unavailable without automatic initialization',
      () async {
    final temp = Directory.systemTemp.createTempSync('zap-missing-');
    try {
      final path = '${temp.path}/missing.sqlite';
      final result = await ZapNwcAttemptJournal(
        path,
        continuityId: _continuityId,
      ).lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash);
      expect(result.status, ZapNwcJournalLookupStatus.unavailable);
      expect(observeRecovery(result), TestRecoveryObservation.unavailable);
      expect(File(path).existsSync(), isFalse);
    } finally {
      temp.deleteSync(recursive: true);
    }
  });
}
