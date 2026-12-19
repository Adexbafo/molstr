import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/security/context_mutation_fence.dart';

void main() {
  test('invalidates synchronously before await and again after failure',
      () async {
    final fence = ContextMutationFence();
    final done = Completer<void>();
    final mutation = fence.mutate(() async {
      await done.future;
      throw StateError('failed');
    });
    expect(fence.generation, 1);
    expect(fence.isMutating, isTrue);
    final expected = expectLater(mutation, throwsStateError);
    done.complete();
    await expected;
    expect(fence.generation, 2);
    expect(fence.isMutating, isFalse);
  });
  test('nested/concurrent mutations retain active fence until all finish',
      () async {
    final fence = ContextMutationFence();
    final a = Completer<void>();
    final b = Completer<void>();
    final first = fence.mutate(() => a.future);
    final second = fence.mutate(() => b.future);
    expect(fence.generation, 2);
    a.complete();
    await first;
    expect(fence.isMutating, isTrue);
    b.complete();
    await second;
    expect(fence.isMutating, isFalse);
    expect(fence.generation, 4);
  });
}
