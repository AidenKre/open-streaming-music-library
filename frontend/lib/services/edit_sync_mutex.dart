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

/// Gives the requests that send the edits of single tracks and those that read
/// the server's tracks (the `/changes` pull, the refetch of one track) their
/// turns, so that what is read never predates an edit whose answer is recorded
/// by the time it is written here. A batch's request runs outside it. A new
/// edit and an answer to a conflict never wait for it: they are written in one
/// transaction, and a pull leaves the open edits on top of what it writes.
/// Giving up a waiting edit does, as its request can be out.
final editSyncMutexProvider = Provider<AsyncMutex>((ref) => AsyncMutex());
