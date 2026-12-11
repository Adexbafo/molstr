import 'dart:async';

import 'zap_coordinator_model.dart';

/// Test-only simulation. These types do not verify anything, make network calls,
/// persist records, send wallet requests, or grant permission to pay.
enum FakeZapStep {
  inspect,
  provider,
  invoice,
  verifyInvoice,
  reserve,
  connect,
  mark,
  response,
}

enum FakeZapResult { stopped, unknown, matchingObservation, alreadyStarted }

/// A controllable fake operation. Cancellation is deliberately non-cooperative:
/// the test can still complete or fail the operation after cancellation.
class FakeZapGate {
  final Completer<void> started = Completer<void>();
  final Completer<bool> result = Completer<bool>();
  int startCount = 0;
  int cancelCount = 0;

  Future<bool> start() {
    startCount++;
    if (!started.isCompleted) started.complete();
    return result.future;
  }

  void cancel() => cancelCount++;
}

/// No real relay exists. [publish] is a synchronous counter, not network I/O.
class FakeZapOperations {
  final Map<FakeZapStep, FakeZapGate> gates = {
    for (final step in FakeZapStep.values) step: FakeZapGate(),
  };
  int publicationAttempts = 0;
  bool throwOnPublish = false;

  void publish() {
    publicationAttempts++;
    if (throwOnPublish) throw StateError('simulated publish failure');
  }
}

/// A single-use, in-memory async exercise of the model using fake gates only.
///
/// The caller supplies a synthetic revision and clock; no real identity,
/// invoice, routing, journal or response is inspected. [beforePublication] is
/// a test hook, not a real atomic fence. Separate instances do not coordinate.
/// In particular this is NOT production integration or payment authorization.
class FakeAsyncZapCoordinator {
  FakeAsyncZapCoordinator({
    required this.operations,
    required this.currentRevision,
    required int Function() clock,
    required int initialRevision,
    required int deadline,
    this.beforePublication,
    this.finalSafetyCheck,
  }) : model = ZapCoordinatorModel(
            clock: clock,
            expectedRevision: initialRevision,
            deadline: deadline);

  final FakeZapOperations operations;
  final int Function() currentRevision;
  final void Function()? beforePublication;

  /// An optional synchronous *test* callback. Existing model tests can omit
  /// it; it is not a production publication fence or payment authorization.
  final bool Function()? finalSafetyCheck;
  final ZapCoordinatorModel model;
  final Completer<void> _stopped = Completer<void>();
  FakeZapGate? _pending;
  bool _used = false;

  /// The test owner must call this when the fake context or time changes;
  /// production would need real lifecycle listeners and a real deadline timer.
  void checkNow() {
    try {
      if (!model.check(revision: currentRevision())) _signalStop();
    } catch (_) {
      model.stop();
      _signalStop();
    }
  }

  void cancel() {
    model.stop();
    _signalStop();
  }

  void _signalStop() {
    if (_stopped.isCompleted) return;
    _pending?.cancel();
    _stopped.complete();
  }

  bool _advance(ZapModelPhase next) {
    final ok = model.advance(next, revision: currentRevision());
    if (!ok) {
      model.stop();
      _signalStop();
    }
    return ok;
  }

  Future<bool?> _await(FakeZapStep step) async {
    checkNow();
    if (model.isTerminal) return null;
    final gate = operations.gates[step]!;
    _pending = gate;
    try {
      // Attaching an error handler before racing ensures a late fake error is
      // observed even when cancellation wins the race.
      final operation = gate.start().then<bool?>((value) => value,
          onError: (Object _, StackTrace __) => null);
      final value = await Future.any<bool?>([
        operation,
        _stopped.future.then<bool?>((_) => null),
      ]);
      if (identical(_pending, gate)) _pending = null;
      checkNow();
      return model.isTerminal ? null : value;
    } catch (_) {
      if (identical(_pending, gate)) _pending = null;
      cancel();
      return null;
    }
  }

  Future<bool> _success(FakeZapStep step) async {
    final value = await _await(step);
    if (value != true) {
      cancel();
      return false;
    }
    return true;
  }

  FakeZapResult _result() => switch (model.phase) {
        ZapModelPhase.matchingPreimage => FakeZapResult.matchingObservation,
        ZapModelPhase.unknown => FakeZapResult.unknown,
        _ => FakeZapResult.stopped,
      };

  Future<FakeZapResult> run() async {
    if (_used) return FakeZapResult.alreadyStarted;
    _used = true;
    try {
      if (!await _success(FakeZapStep.inspect) ||
          !_advance(ZapModelPhase.inspected) ||
          !_advance(ZapModelPhase.resolving) ||
          !await _success(FakeZapStep.provider) ||
          !_advance(ZapModelPhase.requestingInvoice) ||
          !await _success(FakeZapStep.invoice) ||
          !await _success(FakeZapStep.verifyInvoice) ||
          !_advance(ZapModelPhase.invoiceInspected) ||
          !_advance(ZapModelPhase.preparing) ||
          !await _success(FakeZapStep.reserve) ||
          !_advance(ZapModelPhase.connecting) ||
          !await _success(FakeZapStep.connect) ||
          !_advance(ZapModelPhase.marking) ||
          !await _success(FakeZapStep.mark) ||
          !_advance(ZapModelPhase.armed)) {
        return _result();
      }
      beforePublication?.call();
      checkNow();
      if (model.isTerminal) return _result();
      if (finalSafetyCheck != null && !finalSafetyCheck!()) {
        cancel();
        return _result();
      }
      // The revision/deadline is checked again after the synchronous fake
      // callback, then the counter is incremented without an await. This does
      // NOT implement the real NWC publication fence.
      if (!_advance(ZapModelPhase.publicationAttempted)) return _result();
      operations.publish();
      if (!_advance(ZapModelPhase.waiting)) return _result();
      final response = await _await(FakeZapStep.response);
      if (response == null) {
        cancel();
      } else {
        model.observe(matches: response, revision: currentRevision());
      }
      return _result();
    } catch (_) {
      cancel();
      return _result();
    }
  }
}
