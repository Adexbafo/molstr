/// Synchronous, process-wide invalidation for asynchronous credential mutation.
/// Bumps before the first await AND on completion (including failure), so A→B→A
/// and partially failed secure-storage writes cannot resurrect old authority.
class ContextMutationFence {
  int _generation = 0;
  int _pending = 0;
  int get generation => _generation;
  bool get isMutating => _pending != 0;
  Future<T> mutate<T>(Future<T> Function() mutation) async {
    _generation++;
    _pending++;
    try {
      return await mutation();
    } finally {
      _generation++;
      _pending--;
    }
  }
}
