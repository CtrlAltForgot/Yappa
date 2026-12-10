import 'dart:async';

/// Runs one task per key at a time.
///
/// A call that arrives while the key's task is running does not start a
/// second one beside it. It waits for the running task and then runs once
/// more, and every call that arrived in the meantime shares that one extra
/// run. So work is never doubled, and nothing that changed during a run is
/// missed.
class CoalescingRunner<K> {
  final Map<K, Future<void>> _running = {};
  final Map<K, Future<void>> _queued = {};

  bool isRunning(K key) => _running.containsKey(key);

  /// [stillWanted] is asked just before a queued run starts; answering
  /// false drops it (for example after signing out).
  Future<void> run(
    K key,
    Future<void> Function() task, {
    bool Function()? stillWanted,
  }) {
    final running = _running[key];
    if (running != null) {
      return _queued[key] ??= running.then((_) {}, onError: (_) {}).then((_) {
        _queued.remove(key);
        if (stillWanted != null && !stillWanted()) return null;
        return run(key, task, stillWanted: stillWanted);
      });
    }
    late final Future<void> current;
    current = Future<void>.sync(task).whenComplete(() {
      if (identical(_running[key], current)) _running.remove(key);
    });
    _running[key] = current;
    return current;
  }
}
