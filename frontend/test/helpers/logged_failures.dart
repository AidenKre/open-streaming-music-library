import 'package:frontend/playback/failure_log.dart';

/// Keeps what is written to the failure log. An error that is handed to the log
/// is part of its line, so a test of a line sees its text too.
class LoggedFailures {
  final lines = <String>[];
  final stacks = <StackTrace?>[];

  late final override = failureLogProvider.overrideWithValue((
    message, {
    name = '',
    error,
    stackTrace,
  }) {
    lines.add([message, ?error].join(' '));
    stacks.add(stackTrace);
  });
}
