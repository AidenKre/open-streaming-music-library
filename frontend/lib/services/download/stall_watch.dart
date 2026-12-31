import 'dart:async';

import 'package:frontend/services/download/bounded_wait.dart';

/// How long a download's connection may send nothing before it is cut.
const downloadStallLimit = Duration(seconds: 30);

/// [body], ended with a [TimeoutException] once it has sent nothing for
/// [downloadStallLimit]. For a listener that never pauses.
Stream<List<int>> cutWhenStalled(
  Stream<List<int>> body,
  StartTimer startTimer,
) {
  final out = StreamController<List<int>>();
  StreamSubscription<List<int>>? source;
  Timer? stall;
  void end() {
    stall?.cancel();
    unawaited(out.close());
  }

  void arm() {
    stall?.cancel();
    stall = startTimer(downloadStallLimit, () {
      // Not waited for: a dead connection may never finish its cancel.
      source?.cancel().ignore();
      source = null;
      out.addError(
        TimeoutException('No data from the server', downloadStallLimit),
      );
      end();
    });
  }

  out.onListen = () {
    arm();
    source = body.listen(
      (chunk) {
        arm();
        out.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        out.addError(error, stack);
        end();
      },
      onDone: end,
      cancelOnError: true,
    );
  };
  out.onCancel = () {
    stall?.cancel();
    source?.cancel().ignore();
  };
  return out.stream;
}
