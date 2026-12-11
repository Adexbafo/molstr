/// A test-only state model. It performs NO verification, I/O or publication and
/// must never be used as payment authorization or imported by production code.
/// All context revisions and observations are supplied by the test harness.
enum ZapModelPhase {
  created,
  inspected,
  resolving,
  requestingInvoice,
  invoiceInspected,
  preparing,
  connecting,
  marking,
  armed,
  publicationAttempted,
  waiting,
  stopped,
  unknown,
  matchingPreimage,
}

/// Models one attempt in one synchronous owner, not cross-instance ownership.
/// Time and revisions are simulated. This does not implement a secure clock,
/// profile tracking, routing, persistence, cryptography, or a real publish fence.
class ZapCoordinatorModel {
  ZapCoordinatorModel({
    required int Function() clock,
    required this.expectedRevision,
    required this.deadline,
  })  : _clock = clock,
        _lastTick = clock() {
    if (_lastTick < 0 || deadline <= _lastTick) {
      throw ArgumentError('Invalid simulated deadline.');
    }
  }

  /// A previously recorded attempt cannot be safely resumed by this model.
  /// This is deliberately conservative: the store may not say whether the
  /// wallet saw the request. It is not a real database-recovery implementation.
  ZapCoordinatorModel.recovered({required int Function() clock})
      : _clock = clock,
        _lastTick = clock(),
        expectedRevision = 0,
        deadline = 0,
        _phase = ZapModelPhase.unknown;

  final int Function() _clock;
  final int expectedRevision;
  final int deadline;
  int _lastTick;
  ZapModelPhase _phase = ZapModelPhase.created;

  ZapModelPhase get phase => _phase;
  bool get isTerminal => _terminal.contains(_phase);

  /// Advance only along the simulated success path. Invalid, stale and late
  /// callbacks cannot skip steps, revive an attempt, or change a terminal state.
  /// A true result is a MODEL transition, never permission for real I/O.
  bool advance(ZapModelPhase next, {required int revision}) {
    if (!_check(revision)) return false;
    if (_successor[_phase] != next) return false;
    _phase = next;
    return true;
  }

  /// Models rechecking known context and monotonic time at an async boundary.
  bool check({required int revision}) => _check(revision);

  /// Includes explicit cancellation, rejected inputs, busy/unavailable journal,
  /// provider errors and failed preparation. Does not retry or clear anything.
  void stop() {
    if (isTerminal) return;
    _phase =
        _mayBeAmbiguous(_phase) ? ZapModelPhase.unknown : ZapModelPhase.stopped;
  }

  /// Tests supply the result of a hypothetical authenticated, correlated
  /// response and preimage check. This model performs neither check itself.
  /// False, errors, missing response and invalid data all remain unknown.
  bool observe({required bool matches, required int revision}) {
    if (!_check(revision) || _phase != ZapModelPhase.waiting) return false;
    _phase = matches ? ZapModelPhase.matchingPreimage : ZapModelPhase.unknown;
    return true;
  }

  bool _check(int revision) {
    if (isTerminal) return false;
    final now = _clock();
    final invalid =
        now < _lastTick || now >= deadline || revision != expectedRevision;
    if (invalid) {
      stop();
      return false;
    }
    _lastTick = now;
    return true;
  }
}

const _terminal = {
  ZapModelPhase.stopped,
  ZapModelPhase.unknown,
  ZapModelPhase.matchingPreimage,
};

/// Once a simulated marker write has begun, its outcome may be ambiguous even
/// if no publish actually happened. This conservatively includes that stage.
bool _mayBeAmbiguous(ZapModelPhase phase) => const {
      ZapModelPhase.marking,
      ZapModelPhase.armed,
      ZapModelPhase.publicationAttempted,
      ZapModelPhase.waiting,
    }.contains(phase);

const _successor = <ZapModelPhase, ZapModelPhase>{
  ZapModelPhase.created: ZapModelPhase.inspected,
  ZapModelPhase.inspected: ZapModelPhase.resolving,
  ZapModelPhase.resolving: ZapModelPhase.requestingInvoice,
  ZapModelPhase.requestingInvoice: ZapModelPhase.invoiceInspected,
  ZapModelPhase.invoiceInspected: ZapModelPhase.preparing,
  ZapModelPhase.preparing: ZapModelPhase.connecting,
  ZapModelPhase.connecting: ZapModelPhase.marking,
  ZapModelPhase.marking: ZapModelPhase.armed,
  ZapModelPhase.armed: ZapModelPhase.publicationAttempted,
  ZapModelPhase.publicationAttempted: ZapModelPhase.waiting,
};
