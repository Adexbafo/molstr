import 'dart:async';

import 'package:molstr/core/payments/nwc.dart';
import 'package:molstr/core/payments/zap_nwc_response_inspection.dart';

import 'zap_fake_async_coordinator.dart';
import 'zap_fake_fixture_pipeline.dart';

/// These are deterministic in-memory fakes, not a SQLite journal, authenticated
/// NWC transport, payment wallet or production coordinator. They use public test
/// fixtures and never connect to a relay. No result authorizes a payment.
enum FakeReserveMode { normal, busy, unavailable, commitThenUnavailable }

enum FakeWalletReply {
  matching,
  wrongPreimage,
  wrongRequest,
  wrongMethod,
  error
}

class _Record {
  _Record(this.requestId);
  final String requestId;
  bool marked = false;
}

/// Shared only by callers using this exact in-memory instance in one isolate.
/// It deliberately does not simulate durable storage, backups or cross-device
/// coordination. A fresh instance has no history.
class FakeAttemptJournal {
  final Map<String, _Record> _records = {};
  int get count => _records.length;

  bool reserve(String key, String requestId, FakeReserveMode mode) {
    if (mode == FakeReserveMode.busy ||
        mode == FakeReserveMode.unavailable ||
        _records.containsKey(key) ||
        _records.values.any((record) => record.requestId == requestId)) {
      return false;
    }
    _records[key] = _Record(requestId);
    return mode != FakeReserveMode.commitThenUnavailable;
  }

  bool mark(String key, String requestId) {
    final record = _records[key];
    if (record == null || record.requestId != requestId || record.marked) {
      return false;
    }
    record.marked = true;
    return true;
  }

  bool isMarked(String key, String requestId) {
    final record = _records[key];
    return record != null && record.requestId == requestId && record.marked;
  }
}

/// A fake wallet accepts synthetic deliveries. Its NwcResponse is constructed
/// directly and is NOT signed or authenticated, even for a matching preimage.
class FakeWallet {
  FakeWallet({this.reply = FakeWalletReply.matching, this.holdResponse});
  final FakeWalletReply reply;
  final Completer<void>? holdResponse;
  int deliveries = 0;

  void receive() => deliveries++;

  NwcResponse response(String requestId) => NwcResponse(
        requestId:
            reply == FakeWalletReply.wrongRequest ? '33' * 32 : requestId,
        resultType:
            reply == FakeWalletReply.wrongMethod ? 'get_info' : 'pay_invoice',
        success: reply != FakeWalletReply.error,
        errorCode: reply == FakeWalletReply.error ? 'TEST_ERROR' : null,
        result: {
          'preimage':
              (reply == FakeWalletReply.wrongPreimage ? '66' : '55') * 32
        },
      );
}

class FakeWalletOperations extends FakeZapOperations {
  FakeWalletOperations(this.wallet);
  final FakeWallet wallet;
  bool Function()? checkMarked;

  @override
  void publish() {
    super.publish();
    if (checkMarked?.call() != true) {
      throw StateError('fake marker missing');
    }
    wallet.receive();
  }
}

/// Wires the existing fixture pipeline to fake reservation, marker and wallet
/// response gates. requestId is a synthetic fixture, not a signed NWC event ID.
class FakeJournalWalletHarness {
  FakeJournalWalletHarness({
    required this.pipeline,
    required this.operations,
    required this.journal,
    required this.wallet,
    required this.requestId,
    this.reserveMode = FakeReserveMode.normal,
    this.holdReserve,
    this.holdMark,
  }) {
    operations.gates[FakeZapStep.reserve] = _ActionGate(
      release: holdReserve,
      action: () => journal.reserve(_key, requestId, reserveMode),
    );
    operations.gates[FakeZapStep.mark] = _ActionGate(
      release: holdMark,
      action: () => journal.mark(_key, requestId),
    );
    operations.gates[FakeZapStep.response] = _ActionGate(
      release: wallet.holdResponse,
      action: () {
        final hash = pipeline.invoiceInspection?.paymentHash;
        if (hash == null) return false;
        return inspectZapNwcResponse(
              response: wallet.response(requestId),
              expectedRequestId: requestId,
              expectedPaymentHash: hash,
            ) ==
            ZapNwcResponseObservation.matchingPreimage;
      },
    );
    operations.checkMarked = () => journal.isMarked(_key, requestId);
  }

  final FakeFixturePipeline pipeline;
  final FakeWalletOperations operations;
  final FakeAttemptJournal journal;
  final FakeWallet wallet;
  final String requestId;
  final FakeReserveMode reserveMode;
  final Completer<void>? holdReserve;
  final Completer<void>? holdMark;

  String get _key {
    final evidence = pipeline.invoiceInspection;
    if (evidence == null) throw StateError('missing fake inspection');
    return '${evidence.network.name}:${evidence.paymentHash}';
  }
}

/// The optional latch remains able to complete after cancellation, illustrating
/// an uncooperative async journal or response. The coordinator must fence the
/// late result. Completion is visible to tests through [finished].
class _ActionGate extends FakeZapGate {
  _ActionGate({required this.action, this.release});
  final bool Function() action;
  final Completer<void>? release;
  final Completer<void> finished = Completer<void>();

  @override
  Future<bool> start() {
    final pending = super.start();
    Future<void>(() async {
      try {
        if (release != null) await release!.future;
        result.complete(action());
      } catch (_) {
        result.complete(false);
      } finally {
        finished.complete();
      }
    });
    return pending;
  }
}

/// Wait for a late fake gate's work to complete without exposing its data.
Future<void> waitForFakeGate(FakeZapGate gate) =>
    (gate as _ActionGate).finished.future;
