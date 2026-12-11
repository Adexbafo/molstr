import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_invoice_preflight.dart';
import 'package:molstr/core/payments/zap_nwc_attempt_journal.dart';

import 'support/zap_recovery_observation.dart';

const _hash =
    '84126d0dd850199be29021aadbaee68cb9199047b1cb7ec9894ddb1e3562783c';
const _requestId =
    '1212121212121212121212121212121212121212121212121212121212121212';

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
      final journal = ZapNwcAttemptJournal(path);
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
        expect(child.kill(ProcessSignal.sigkill), isTrue);
        final exitCode =
            await child.exitCode.timeout(const Duration(seconds: 15));
        expect(exitCode, isNot(0), reason: 'Worker must not exit normally.');
        await outputClosed.future.timeout(const Duration(seconds: 15));
        final reopened = ZapNwcAttemptJournal(path);
        final found = await reopened.lookup(
            network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash);
        final committed =
            mode != 'before-reservation' && mode != 'during-reservation';
        expect(
            found.status,
            committed
                ? ZapNwcJournalLookupStatus.found
                : ZapNwcJournalLookupStatus.notFound);
        expect(observeRecovery(found), TestRecoveryObservation.unknown);
        if (committed) {
          expect(found.requestId, _requestId);
          // A duplicate is refused locally. No transport or payment retry occurs.
          expect(
              await reopened.reserve(
                  network: ZapInvoiceNetwork.bitcoin,
                  paymentHash: _hash,
                  requestId: '34' * 32),
              ZapNwcJournalResult.duplicate);
        }
        expect(fakeEvents, mode == 'published' || mode == 'response' ? 1 : 0);
        // The test never starts a recovery transport. A missing row is not
        // payment authorization and cannot detect rollback or another actor.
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

  test('null-id reservation remains unknown to test-only recovery', () async {
    final temp = Directory.systemTemp.createTempSync('zap-uncorrelated-');
    try {
      final store = ZapNwcAttemptJournal('${temp.path}/journal.sqlite');
      expect(await store.initializeNew(), ZapNwcJournalResult.created);
      expect(
          await store.reserve(
              network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash),
          ZapNwcJournalResult.reserved);
      final found = await store.lookup(
          network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash);
      expect(found.status, ZapNwcJournalLookupStatus.uncorrelated);
      expect(observeRecovery(found), TestRecoveryObservation.unknown);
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
      final store = ZapNwcAttemptJournal(path);
      expect(await store.initializeNew(), ZapNwcJournalResult.created);
      File(path).copySync(backup);
      expect(
          await store.reserve(
              network: ZapInvoiceNetwork.bitcoin,
              paymentHash: _hash,
              requestId: _requestId),
          ZapNwcJournalResult.reserved);
      // Only a disposable test database is replaced. A valid restored file
      // cannot reveal that the reservation existed in a later database state.
      File(backup).copySync(path);
      final found = await ZapNwcAttemptJournal(path)
          .lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash);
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
      final result = await ZapNwcAttemptJournal(path)
          .lookup(network: ZapInvoiceNetwork.bitcoin, paymentHash: _hash);
      expect(result.status, ZapNwcJournalLookupStatus.unavailable);
      expect(observeRecovery(result), TestRecoveryObservation.unavailable);
      expect(File(path).existsSync(), isFalse);
    } finally {
      temp.deleteSync(recursive: true);
    }
  });
}
