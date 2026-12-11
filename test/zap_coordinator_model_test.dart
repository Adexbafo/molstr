import 'package:flutter_test/flutter_test.dart';

import 'support/zap_coordinator_model.dart';

class SimulatedClock {
  int now = 100;
  int read() => now;
}

const path = <ZapModelPhase>[
  ZapModelPhase.created,
  ZapModelPhase.inspected,
  ZapModelPhase.resolving,
  ZapModelPhase.requestingInvoice,
  ZapModelPhase.invoiceInspected,
  ZapModelPhase.preparing,
  ZapModelPhase.connecting,
  ZapModelPhase.marking,
  ZapModelPhase.armed,
  ZapModelPhase.publicationAttempted,
  ZapModelPhase.waiting,
];

bool ambiguous(ZapModelPhase phase) =>
    path.indexOf(phase) >= path.indexOf(ZapModelPhase.marking);

void main() {
  late SimulatedClock clock;
  late ZapCoordinatorModel model;
  setUp(() {
    clock = SimulatedClock();
    model = ZapCoordinatorModel(
        clock: clock.read, expectedRevision: 7, deadline: 200);
  });

  void to(ZapModelPhase target) {
    for (final next in path.skip(1).take(path.indexOf(target))) {
      expect(model.advance(next, revision: 7), isTrue, reason: '$next');
    }
    expect(model.phase, target);
  }

  test('success path is ordered and matching preimage is only an observation',
      () {
    to(ZapModelPhase.waiting);
    expect(model.observe(matches: true, revision: 7), isTrue);
    expect(model.phase, ZapModelPhase.matchingPreimage);
    expect(model.isTerminal, isTrue);
    expect(model.advance(ZapModelPhase.created, revision: 7), isFalse);
  });

  test('invalid start deadlines fail immediately', () {
    expect(
        () => ZapCoordinatorModel(
            clock: clock.read, expectedRevision: 7, deadline: 100),
        throwsArgumentError);
    expect(
        () => ZapCoordinatorModel(
            clock: () => -1, expectedRevision: 7, deadline: 100),
        throwsArgumentError);
  });

  test('a callback cannot skip, repeat, reverse or revive phases', () {
    expect(model.advance(ZapModelPhase.connecting, revision: 7), isFalse);
    expect(model.phase, ZapModelPhase.created);
    expect(model.advance(ZapModelPhase.inspected, revision: 7), isTrue);
    expect(model.advance(ZapModelPhase.inspected, revision: 7), isFalse);
    expect(model.advance(ZapModelPhase.created, revision: 7), isFalse);
    expect(model.phase, ZapModelPhase.inspected);
    model.stop();
    expect(model.advance(ZapModelPhase.resolving, revision: 7), isFalse);
    expect(model.phase, ZapModelPhase.stopped);
  });

  test('only the documented successor is accepted at every phase', () {
    for (var index = 0; index < path.length; index++) {
      for (final candidate in ZapModelPhase.values) {
        final instance = ZapCoordinatorModel(
            clock: clock.read, expectedRevision: 7, deadline: 200);
        for (final next in path.skip(1).take(index)) {
          expect(instance.advance(next, revision: 7), isTrue);
        }
        final before = instance.phase;
        final allowed = index + 1 < path.length && candidate == path[index + 1];
        expect(instance.advance(candidate, revision: 7), allowed,
            reason: 'from $before to $candidate');
        expect(instance.phase, allowed ? candidate : before);
      }
    }
  });

  for (final phase in path) {
    test('stop at $phase is terminal and conservative', () {
      to(phase);
      model.stop();
      expect(model.phase,
          ambiguous(phase) ? ZapModelPhase.unknown : ZapModelPhase.stopped);
      model.stop();
      expect(model.advance(ZapModelPhase.publicationAttempted, revision: 7),
          isFalse);
      expect(model.observe(matches: true, revision: 7), isFalse);
    });

    test('changed context at $phase invalidates the attempt', () {
      to(phase);
      expect(model.check(revision: 8), isFalse);
      expect(model.phase,
          ambiguous(phase) ? ZapModelPhase.unknown : ZapModelPhase.stopped);
      expect(model.check(revision: 7), isFalse);
    });

    test('deadline at $phase invalidates the attempt', () {
      to(phase);
      clock.now = 200;
      expect(model.check(revision: 7), isFalse);
      expect(model.phase,
          ambiguous(phase) ? ZapModelPhase.unknown : ZapModelPhase.stopped);
    });

    if (phase != ZapModelPhase.waiting) {
      test('late success at $phase cannot advance after context change', () {
        to(phase);
        final next = path[path.indexOf(phase) + 1];
        expect(model.advance(next, revision: 8), isFalse);
        expect(model.phase,
            ambiguous(phase) ? ZapModelPhase.unknown : ZapModelPhase.stopped);
      });

      test('late success at $phase cannot advance after deadline', () {
        to(phase);
        clock.now = 200;
        final next = path[path.indexOf(phase) + 1];
        expect(model.advance(next, revision: 7), isFalse);
        expect(model.phase,
            ambiguous(phase) ? ZapModelPhase.unknown : ZapModelPhase.stopped);
      });
    }

    test('clock rollback at $phase invalidates the attempt', () {
      to(phase);
      clock.now = 99;
      expect(model.check(revision: 7), isFalse);
      expect(model.phase,
          ambiguous(phase) ? ZapModelPhase.unknown : ZapModelPhase.stopped);
    });
  }

  test('deadline and revision are checked at each attempted advance', () {
    to(ZapModelPhase.armed);
    clock.now = 200;
    expect(model.advance(ZapModelPhase.publicationAttempted, revision: 7),
        isFalse);
    expect(model.phase, ZapModelPhase.unknown);
  });

  test('late journal marker completion cannot revive a cancelled attempt', () {
    to(ZapModelPhase.marking);
    model.stop();
    expect(model.advance(ZapModelPhase.armed, revision: 7), isFalse);
    expect(model.phase, ZapModelPhase.unknown);
  });

  test('journal busy or unavailable before marker stops without publication',
      () {
    to(ZapModelPhase.preparing);
    model.stop();
    expect(model.phase, ZapModelPhase.stopped);
    expect(model.advance(ZapModelPhase.connecting, revision: 7), isFalse);
  });

  test('response errors or mismatches remain unknown', () {
    to(ZapModelPhase.waiting);
    expect(model.observe(matches: false, revision: 7), isTrue);
    expect(model.phase, ZapModelPhase.unknown);
    expect(model.observe(matches: true, revision: 7), isFalse);
  });

  test('late or changed-context response cannot become matching', () {
    to(ZapModelPhase.waiting);
    expect(model.observe(matches: true, revision: 8), isFalse);
    expect(model.phase, ZapModelPhase.unknown);
  });

  test('restart with a prior record is unknown and cannot be resumed', () {
    final recovered = ZapCoordinatorModel.recovered(clock: clock.read);
    expect(recovered.phase, ZapModelPhase.unknown);
    for (final phase in path) {
      expect(recovered.advance(phase, revision: 0), isFalse);
    }
    expect(recovered.observe(matches: true, revision: 0), isFalse);
  });

  test('independent models do not coordinate duplicate attempts', () {
    final other = ZapCoordinatorModel(
        clock: clock.read, expectedRevision: 7, deadline: 200);
    expect(model.advance(ZapModelPhase.inspected, revision: 7), isTrue);
    expect(other.advance(ZapModelPhase.inspected, revision: 7), isTrue);
    // This documented limitation requires a separately reviewed owner/journal.
  });
}
