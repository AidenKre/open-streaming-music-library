import 'dart:async';
import 'dart:io';

/// How long a body may send nothing before the connection counts as lost.
const _silenceLimit = Duration(seconds: 60);

/// The canceller given to `registerCanceller` was called, or the download was
/// no longer wanted when its body was about to be read.
class DownloadCancelled implements Exception {}

/// Writes [body] to [sink] and closes both, whatever happens. Returns how many
/// bytes came.
///
/// Throws a [TimeoutException] when nothing comes for [_silenceLimit], the
/// error of a write as soon as it fails, and [DownloadCancelled]. What comes
/// while [isWanted] is false is dropped.
Future<int> writeDownloadBody(
  Stream<List<int>> body,
  IOSink sink, {
  required bool Function() isWanted,
  required void Function(int received) onReceived,
  required void Function(Future<void> Function() canceller) registerCanceller,
  required void Function() unregisterCanceller,
}) async {
  final ended = Completer<void>();
  void fail(Object error, [StackTrace? stackTrace]) {
    if (!ended.isCompleted) ended.completeError(error, stackTrace);
  }

  // A failed write is told by `done` alone.
  unawaited(sink.done.then((_) {}, onError: fail));
  registerCanceller(() async => fail(DownloadCancelled()));
  var received = 0;
  final subscription = body
      .timeout(_silenceLimit)
      .listen(
        (chunk) {
          if (!isWanted()) return;
          sink.add(chunk);
          received += chunk.length;
          onReceived(received);
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete();
        },
        onError: fail,
        cancelOnError: true,
      );
  try {
    if (!isWanted()) fail(DownloadCancelled());
    await ended.future;
  } finally {
    unregisterCanceller();
    // Not waited for: a dead connection may never confirm it.
    subscription.cancel().ignore();
    // Throws the error of a write that failed after the last chunk came.
    await sink.close();
  }
  return received;
}
