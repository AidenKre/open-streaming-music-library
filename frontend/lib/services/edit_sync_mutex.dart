import 'dart:async';

import 'package:riverpod/riverpod.dart';

/// A minimal FIFO async mutex.
class AsyncMutex {
  Future<void> _tail = Future.value();

  /// Runs [action] once all previously-queued actions have finished. The
  /// returned future completes with [action]'s result (or error). The internal
  /// chain never propagates errors, so one failed action can't wedge the lock.
  Future<T> run<T>(Future<T> Function() action) {
    final release = Completer<void>();
    final previous = _tail;
    _tail = release.future;
    return previous.then((_) async {
      try {
        return await action();
      } finally {
        release.complete();
      }
    });
  }
}

/// Serializes the outbox's local **optimistic write** and its **flush** of
/// single tracks against the `/changes` **pull**, so a pull's blind full-row
/// upsert can never clobber an edit that is being applied or flushed, and vice
/// versa. A batch's request runs outside it.
final editSyncMutexProvider = Provider<AsyncMutex>((ref) => AsyncMutex());
