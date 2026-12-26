import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:riverpod/riverpod.dart';

/// Runs an action that the user asked for, also while another one is out, and
/// gives whether it went through. When it throws, the sentence `failure` is
/// shown and the log gets the kind of the error, never its text: that can hold
/// a path or SQL.
typedef RunOrTell =
    Future<bool> Function(
      Future<void> Function() action, {
      required String failure,
    });

/// Whoever reads it before the first wait can use it after its page has gone.
final runOrTellProvider = Provider<RunOrTell>((ref) {
  final effects = ref.watch(effectsCommandsProvider);
  final log = ref.watch(failureLogProvider);
  return (action, {required failure}) async {
    try {
      await action();
      return true;
    } catch (error, stack) {
      log(
        '$failure ${error.runtimeType}',
        name: 'RunOrTell',
        stackTrace: stack,
      );
      effects.showToast(ToastMessage(failure));
      return false;
    }
  };
});
