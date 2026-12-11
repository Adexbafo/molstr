import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nostr_event.dart';

import 'support/zap_fake_async_coordinator.dart';
import 'support/zap_fake_fixture_pipeline.dart';
import 'support/zap_fake_journal_wallet.dart';

const _dir = 'test/fixtures/zap_validation';
const _sender =
    '2c0b7cf95324a07d05398b240174dc0c2be444d96b159aa6c7f7b1e668680991';
String fixture(String name) => File('$_dir/$name').readAsStringSync();
NostrEvent event(String name) => NostrEvent.fromJsonVerified(
    jsonDecode(fixture(name)) as Map<String, dynamic>)!;

void main() {
  final note = event('target.json');
  final request = event('request.json');
  final now =
      DateTime.fromMillisecondsSinceEpoch(1700000100 * 1000, isUtc: true);
  final profile = NostrEvent.sign(
    privateKeyHex: '11' * 32,
    kind: 0,
    createdAt: 1700000001,
    content: jsonEncode({'lud16': 'alice@zaptest.example.org'}),
  );

  FakeJournalWalletHarness create({
    required FakeAttemptJournal journal,
    required FakeWallet wallet,
    String? requestId,
    FakeReserveMode reserveMode = FakeReserveMode.normal,
    Completer<void>? holdReserve,
    Completer<void>? holdMark,
    void Function()? beforePublication,
  }) {
    final operations = FakeWalletOperations(wallet);
    final pipeline = FakeFixturePipeline(
      target: note,
      profile: profile,
      request: request,
      expectedSender: _sender,
      invoice: fixture('invoice.txt').trim(),
      requestTime: now,
      invoiceTime: now,
      fakeOperations: operations,
      beforePublication: beforePublication,
    );
    return FakeJournalWalletHarness(
      pipeline: pipeline,
      operations: operations,
      journal: journal,
      wallet: wallet,
      requestId: requestId ?? '12' * 32,
      reserveMode: reserveMode,
      holdReserve: holdReserve,
      holdMark: holdMark,
    );
  }

  Future<void> started(FakeJournalWalletHarness h, FakeZapStep step) =>
      h.operations.gates[step]!.started.future
          .timeout(const Duration(seconds: 3));

  test('fake wallet matching preimage is only an unauthenticated observation',
      () async {
    final journal = FakeAttemptJournal();
    final wallet = FakeWallet();
    final h = create(journal: journal, wallet: wallet);
    expect(
        await h.pipeline.coordinator.run(), FakeZapResult.matchingObservation);
    expect(journal.count, 1);
    expect(h.pipeline.invoiceInspection, isNotNull);
    expect(wallet.deliveries, 1);
    expect(h.operations.publicationAttempts, 1);
    expect(await h.pipeline.coordinator.run(), FakeZapResult.alreadyStarted);
  });

  for (final reply in [
    FakeWalletReply.wrongPreimage,
    FakeWalletReply.wrongRequest,
    FakeWalletReply.wrongMethod,
    FakeWalletReply.error
  ]) {
    test('fake wallet $reply remains unknown, without automatic retry',
        () async {
      final wallet = FakeWallet(reply: reply);
      final h = create(journal: FakeAttemptJournal(), wallet: wallet);
      expect(await h.pipeline.coordinator.run(), FakeZapResult.unknown);
      expect(wallet.deliveries, 1);
      expect(h.operations.publicationAttempts, 1);
      expect(await h.pipeline.coordinator.run(), FakeZapResult.alreadyStarted);
      expect(wallet.deliveries, 1);
    });
  }

  test('shared fake journal blocks a second attempt for same invoice',
      () async {
    final journal = FakeAttemptJournal();
    final hold = Completer<void>();
    final wallet = FakeWallet(holdResponse: hold);
    final first = create(journal: journal, wallet: wallet);
    final pending = first.pipeline.coordinator.run();
    await started(first, FakeZapStep.response);
    final second =
        create(journal: journal, wallet: wallet, requestId: '34' * 32);
    expect(await second.pipeline.coordinator.run(), FakeZapResult.stopped);
    expect(wallet.deliveries, 1);
    expect(second.operations.publicationAttempts, 0);
    first.pipeline.coordinator.cancel();
    expect(await pending, FakeZapResult.unknown);
    hold.complete();
    await waitForFakeGate(first.operations.gates[FakeZapStep.response]!);
    expect(wallet.deliveries, 1);
  });

  for (final mode in [
    FakeReserveMode.busy,
    FakeReserveMode.unavailable,
    FakeReserveMode.commitThenUnavailable
  ]) {
    test('fake journal $mode stops before any fake wallet delivery', () async {
      final journal = FakeAttemptJournal();
      final wallet = FakeWallet();
      final first = create(journal: journal, wallet: wallet, reserveMode: mode);
      expect(await first.pipeline.coordinator.run(), FakeZapResult.stopped);
      expect(first.operations.publicationAttempts, 0);
      expect(wallet.deliveries, 0);
      expect(
          journal.count, mode == FakeReserveMode.commitThenUnavailable ? 1 : 0);
      if (mode == FakeReserveMode.commitThenUnavailable) {
        final other =
            create(journal: journal, wallet: wallet, requestId: '34' * 32);
        expect(await other.pipeline.coordinator.run(), FakeZapResult.stopped);
        expect(wallet.deliveries, 0);
      }
    });
  }

  test('cancelled reservation may commit late but cannot publish', () async {
    final release = Completer<void>();
    final journal = FakeAttemptJournal();
    final wallet = FakeWallet();
    final h = create(journal: journal, wallet: wallet, holdReserve: release);
    final run = h.pipeline.coordinator.run();
    await started(h, FakeZapStep.reserve);
    h.pipeline.coordinator.cancel();
    expect(await run, FakeZapResult.stopped);
    release.complete();
    await waitForFakeGate(h.operations.gates[FakeZapStep.reserve]!);
    expect(journal.count, 1);
    expect(wallet.deliveries, 0);
    final other =
        create(journal: journal, wallet: wallet, requestId: '34' * 32);
    expect(await other.pipeline.coordinator.run(), FakeZapResult.stopped);
    expect(wallet.deliveries, 0);
  });

  test('cancelled marker may finish late but cannot publish', () async {
    final release = Completer<void>();
    final journal = FakeAttemptJournal();
    final wallet = FakeWallet();
    final h = create(journal: journal, wallet: wallet, holdMark: release);
    final run = h.pipeline.coordinator.run();
    await started(h, FakeZapStep.mark);
    h.pipeline.coordinator.cancel();
    expect(await run, FakeZapResult.unknown);
    release.complete();
    await waitForFakeGate(h.operations.gates[FakeZapStep.mark]!);
    expect(journal.count, 1);
    expect(wallet.deliveries, 0);
    final other =
        create(journal: journal, wallet: wallet, requestId: '34' * 32);
    expect(await other.pipeline.coordinator.run(), FakeZapResult.stopped);
    expect(wallet.deliveries, 0);
  });

  test('same fake request id cannot reserve two different keys', () {
    final journal = FakeAttemptJournal();
    final id = '12' * 32;
    expect(journal.reserve('bitcoin:${'aa' * 32}', id, FakeReserveMode.normal),
        isTrue);
    expect(journal.reserve('bitcoin:${'bb' * 32}', id, FakeReserveMode.normal),
        isFalse);
    expect(journal.count, 1);
  });

  test('changed context after fake marker stops before fake wallet delivery',
      () async {
    final journal = FakeAttemptJournal();
    final wallet = FakeWallet();
    late FakeJournalWalletHarness h;
    h = create(
        journal: journal,
        wallet: wallet,
        beforePublication: () => h.pipeline.revision++);
    expect(await h.pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(journal.count, 1);
    expect(h.operations.publicationAttempts, 0);
    expect(wallet.deliveries, 0);
    final other =
        create(journal: journal, wallet: wallet, requestId: '34' * 32);
    expect(await other.pipeline.coordinator.run(), FakeZapResult.stopped);
    expect(wallet.deliveries, 0);
  });

  test('invoice expiry after fake marker stops before fake wallet delivery',
      () async {
    final journal = FakeAttemptJournal();
    final wallet = FakeWallet();
    late FakeJournalWalletHarness h;
    h = create(
        journal: journal,
        wallet: wallet,
        beforePublication: () {
          h.pipeline.invoiceTime = now.add(const Duration(hours: 2));
        });
    expect(await h.pipeline.coordinator.run(), FakeZapResult.unknown);
    expect(journal.count, 1);
    expect(h.pipeline.invoiceFreshAtBoundary, isFalse);
    expect(h.operations.publicationAttempts, 0);
    expect(wallet.deliveries, 0);
  });

  test('the fake local journal does not prevent replay by another actor',
      () async {
    final wallet = FakeWallet();
    final h = create(journal: FakeAttemptJournal(), wallet: wallet);
    expect(
        await h.pipeline.coordinator.run(), FakeZapResult.matchingObservation);
    wallet
        .receive(); // Direct external replay in this toy model, not NWC traffic.
    expect(h.operations.publicationAttempts, 1);
    expect(wallet.deliveries, 2);
  });

  test('recreating a fake journal bypasses its local duplicate protection',
      () async {
    final wallet = FakeWallet();
    final first = create(journal: FakeAttemptJournal(), wallet: wallet);
    final other = create(
        journal: FakeAttemptJournal(), wallet: wallet, requestId: '34' * 32);
    expect(await first.pipeline.coordinator.run(),
        FakeZapResult.matchingObservation);
    expect(await other.pipeline.coordinator.run(),
        FakeZapResult.matchingObservation);
    // This deliberately unsafe result illustrates why a new store is not retry authorization.
    expect(wallet.deliveries, 2);
  });
}
