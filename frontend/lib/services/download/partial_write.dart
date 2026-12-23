import 'dart:io';

/// Waits for [body] to end, then flushes and closes [sink]. A write that fails
/// ends the wait with its error: after one, [IOSink.flush] alone may never
/// complete.
Future<void> writeThrough(IOSink sink, Future<void> body) async {
  try {
    await Future.any<void>([body.then((_) => sink.flush()), sink.done]);
  } catch (_) {
    try {
      await sink.close();
    } catch (_) {
      // The first error is the one to report.
    }
    rethrow;
  }
  await sink.close();
}
