import 'package:flutter_test/flutter_test.dart';

import 'support/zap_coordinator_model.dart';
import 'support/zap_fake_async_coordinator.dart';

class FakeContext {
  int now = 100;
  int revision = 7;
}

const steps = FakeZapStep.values;

void main() {
  late FakeContext context;
  late FakeZapOperations operations;
  late FakeAsyncZapCoordinator coordinator;
  setUp(() {
    context = FakeContext();
    operations = FakeZapOperations();
    coordinator = FakeAsyncZapCoordinator(
      operations: operations,
      currentRevision: () => context.revision,
      clock: () => context.now,
      initialRevision: 7,
      deadline: 200,
    );
  });

  Future<void> waitStarted(FakeZapStep step) =>
      operations.gates[step]!.started.future
          .timeout(const Duration(seconds: 3));

  Future<void> completeBefore(FakeZapStep target) async {
    for (final step in steps.take(steps.indexOf(target))) {
      await waitStarted(step);
      operations.gates[step]!.result.complete(true);
    }
    await waitStarted(target);
  }

  test('successful simulated chain attempts exactly one fake publication',
      () async {
    final run = coordinator.run();
    await completeBefore(FakeZapStep.response);
    expect(operations.publicationAttempts, 1);
    operations.gates[FakeZapStep.response]!.result.complete(true);
    expect(await run, FakeZapResult.matchingObservation);
    expect(coordinator.model.phase, ZapModelPhase.matchingPreimage);
    expect(await coordinator.run(), FakeZapResult.alreadyStarted);
    expect(operations.publicationAttempts, 1);
  });

  test('the same instance refuses simultaneous duplicate starts', () async {
    final first = coordinator.run();
    await waitStarted(FakeZapStep.inspect);
    expect(await coordinator.run(), FakeZapResult.alreadyStarted);
    expect(operations.gates[FakeZapStep.inspect]!.startCount, 1);
    coordinator.cancel();
    expect(await first, FakeZapResult.stopped);
    expect(operations.publicationAttempts, 0);
  });

  test('a pre-cancelled instance starts no fake operations', () async {
    coordinator.cancel();
    expect(await coordinator.run(), FakeZapResult.stopped);
    expect(
        operations.gates.values.every((gate) => gate.startCount == 0), isTrue);
    expect(operations.publicationAttempts, 0);
  });

  for (final step in steps) {
    final ambiguous = step == FakeZapStep.mark || step == FakeZapStep.response;
    final expected = ambiguous ? FakeZapResult.unknown : FakeZapResult.stopped;
    final published = step == FakeZapStep.response ? 1 : 0;

    test('cancel while $step is pending fences a late success', () async {
      final run = coordinator.run();
      await completeBefore(step);
      coordinator.cancel();
      expect(await run.timeout(const Duration(seconds: 3)), expected);
      expect(operations.gates[step]!.cancelCount, 1);
      operations.gates[step]!.result.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(operations.publicationAttempts, published);
      expect(await coordinator.run(), FakeZapResult.alreadyStarted);
    });

    test('context invalidation while $step is pending fences a late success',
        () async {
      final run = coordinator.run();
      await completeBefore(step);
      context.revision++;
      coordinator.checkNow();
      expect(await run.timeout(const Duration(seconds: 3)), expected);
      expect(operations.gates[step]!.cancelCount, 1);
      operations.gates[step]!.result.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(operations.publicationAttempts, published);
    });

    test('deadline while $step is pending fences a late success', () async {
      final run = coordinator.run();
      await completeBefore(step);
      context.now = 200;
      coordinator.checkNow();
      expect(await run.timeout(const Duration(seconds: 3)), expected);
      operations.gates[step]!.result.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(operations.publicationAttempts, published);
    });

    test('unannounced context change at $step rejects its completed result',
        () async {
      final run = coordinator.run();
      await completeBefore(step);
      context.revision++;
      operations.gates[step]!.result.complete(true);
      expect(await run.timeout(const Duration(seconds: 3)), expected);
      expect(operations.publicationAttempts, published);
      for (final later in steps.skip(steps.indexOf(step) + 1)) {
        expect(operations.gates[later]!.startCount, 0, reason: '$later');
      }
    });

    test('thrown fake operation error at $step fails closed', () async {
      final run = coordinator.run();
      await completeBefore(step);
      operations.gates[step]!.result.completeError(StateError('fake'));
      expect(await run.timeout(const Duration(seconds: 3)), expected);
      expect(operations.publicationAttempts, published);
    });

    test('fake failure at $step never causes a later publication', () async {
      final run = coordinator.run();
      await completeBefore(step);
      operations.gates[step]!.result.complete(false);
      expect(await run.timeout(const Duration(seconds: 3)), expected);
      expect(operations.publicationAttempts, published);
    });
  }

  test('late fake operation error after cancellation is handled', () async {
    final run = coordinator.run();
    await completeBefore(FakeZapStep.reserve);
    coordinator.cancel();
    expect(await run, FakeZapResult.stopped);
    operations.gates[FakeZapStep.reserve]!.result
        .completeError(StateError('fake'));
    await Future<void>.delayed(Duration.zero);
    expect(operations.publicationAttempts, 0);
  });

  test('change immediately before fake publication closes the gate', () async {
    coordinator = FakeAsyncZapCoordinator(
      operations: operations,
      currentRevision: () => context.revision,
      clock: () => context.now,
      initialRevision: 7,
      deadline: 200,
      beforePublication: () => context.revision++,
    );
    final run = coordinator.run();
    await completeBefore(FakeZapStep.mark);
    operations.gates[FakeZapStep.mark]!.result.complete(true);
    expect(await run, FakeZapResult.unknown);
    expect(operations.publicationAttempts, 0);
  });

  test('expiry immediately before fake publication closes the gate', () async {
    coordinator = FakeAsyncZapCoordinator(
      operations: operations,
      currentRevision: () => context.revision,
      clock: () => context.now,
      initialRevision: 7,
      deadline: 200,
      beforePublication: () => context.now = 200,
    );
    final run = coordinator.run();
    await completeBefore(FakeZapStep.mark);
    operations.gates[FakeZapStep.mark]!.result.complete(true);
    expect(await run, FakeZapResult.unknown);
    expect(operations.publicationAttempts, 0);
  });

  test('cancellation immediately before fake publication closes the gate',
      () async {
    coordinator = FakeAsyncZapCoordinator(
      operations: operations,
      currentRevision: () => context.revision,
      clock: () => context.now,
      initialRevision: 7,
      deadline: 200,
      beforePublication: () => coordinator.cancel(),
    );
    final run = coordinator.run();
    await completeBefore(FakeZapStep.mark);
    operations.gates[FakeZapStep.mark]!.result.complete(true);
    expect(await run, FakeZapResult.unknown);
    expect(operations.publicationAttempts, 0);
  });

  test('clock rollback immediately before fake publication closes the gate',
      () async {
    coordinator = FakeAsyncZapCoordinator(
      operations: operations,
      currentRevision: () => context.revision,
      clock: () => context.now,
      initialRevision: 7,
      deadline: 200,
      beforePublication: () => context.now = 99,
    );
    final run = coordinator.run();
    await completeBefore(FakeZapStep.mark);
    operations.gates[FakeZapStep.mark]!.result.complete(true);
    expect(await run, FakeZapResult.unknown);
    expect(operations.publicationAttempts, 0);
  });

  test('false or throwing synchronous fake final checks stop without publish',
      () async {
    for (final throws in [false, true]) {
      final localOperations = FakeZapOperations();
      final local = FakeAsyncZapCoordinator(
        operations: localOperations,
        currentRevision: () => context.revision,
        clock: () => context.now,
        initialRevision: 7,
        deadline: 200,
        finalSafetyCheck: () {
          if (throws) throw StateError('test');
          return false;
        },
      );
      final run = local.run();
      for (final step in steps.take(steps.indexOf(FakeZapStep.mark) + 1)) {
        await localOperations.gates[step]!.started.future
            .timeout(const Duration(seconds: 3));
        localOperations.gates[step]!.result.complete(true);
      }
      expect(await run, FakeZapResult.unknown);
      expect(localOperations.publicationAttempts, 0);
    }
  });

  test('context change inside fake final check stops without publish',
      () async {
    coordinator = FakeAsyncZapCoordinator(
      operations: operations,
      currentRevision: () => context.revision,
      clock: () => context.now,
      initialRevision: 7,
      deadline: 200,
      finalSafetyCheck: () {
        context.revision++;
        return true;
      },
    );
    final run = coordinator.run();
    await completeBefore(FakeZapStep.mark);
    operations.gates[FakeZapStep.mark]!.result.complete(true);
    expect(await run, FakeZapResult.unknown);
    expect(operations.publicationAttempts, 0);
  });

  test('exception from a fake publish attempt stays unknown, without retry',
      () async {
    operations.throwOnPublish = true;
    final run = coordinator.run();
    await completeBefore(FakeZapStep.mark);
    operations.gates[FakeZapStep.mark]!.result.complete(true);
    expect(await run, FakeZapResult.unknown);
    expect(operations.publicationAttempts, 1);
    expect(await coordinator.run(), FakeZapResult.alreadyStarted);
    expect(operations.publicationAttempts, 1);
  });
}
