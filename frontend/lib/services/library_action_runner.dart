import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

/// Starts library actions for one view model, one at a time: while an action
/// is under way, every other start is ignored. What the user has to know of an
/// action goes to the effects queue as a toast, also when the view model has
/// ended by then.
///
/// A view model makes one in `build`; a `build` that runs again makes a new
/// one, which is not busy.
class LibraryActionRunner {
  /// [onBusy] hears true when an action starts and false when it has ended,
  /// for as long as [ref] is mounted.
  LibraryActionRunner(Ref ref, {required void Function(bool busy) onBusy});

  /// Runs a play or queue [action] and returns its outcome: [Failed] when it
  /// threw, null when it was ignored.
  ///
  /// The toast of a failed start can run [action] again after the view model
  /// has ended, so [action] uses the controls it is handed and never the view
  /// model's ref.
  Future<PlaybackOutcome?> run(
    Future<PlaybackOutcome> Function(LibraryActionControls actions) action,
  ) => throw UnimplementedError();

  /// Runs a download or delete [action], with the sentence [failure] to show
  /// if it throws. Returns whether it went through: false also when it was
  /// ignored.
  Future<bool> runDownloadAction(
    Future<void> Function(LibraryActionControls actions) action, {
    required String failure,
  }) => throw UnimplementedError();
}
