import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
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
  LibraryActionRunner(Ref ref, {required void Function(bool busy) onBusy})
    : _ref = ref,
      _onBusy = onBusy,
      _actions = ref.read(libraryActionsProvider),
      _effects = ref.read(effectsCommandsProvider);

  final Ref _ref;
  final ValueChanged<bool> _onBusy;

  // Read once: an action can end, or be tried again, after [_ref] is unmounted.
  final LibraryActionControls _actions;
  final EffectsCommands _effects;

  bool _busy = false;

  /// Runs a play or queue [action] and returns its outcome: [Failed] when it
  /// threw, null when it was ignored.
  ///
  /// The toast of a failed start can run [action] again after the view model
  /// has ended, so [action] uses the controls it is handed and never the view
  /// model's ref.
  Future<PlaybackOutcome?> run(
    Future<PlaybackOutcome> Function(LibraryActionControls actions) action,
  ) async {
    PlaybackOutcome? result;
    await _unlessBusy(() async {
      final outcome = result = await _outcomeOf(action);
      final toast = playbackOutcomeToast(
        outcome,
        tryAgain: () => unawaited(run(action)),
      );
      if (toast != null) _effects.showToast(toast);
    });
    return result;
  }

  Future<PlaybackOutcome> _outcomeOf(
    Future<PlaybackOutcome> Function(LibraryActionControls actions) action,
  ) async {
    try {
      return await action(_actions);
    } catch (error, stack) {
      developer.log(
        'Playback action failed',
        name: 'LibraryActionRunner',
        error: error,
        stackTrace: stack,
      );
      return Failed(error);
    }
  }

  /// Runs a download or delete [action], with the sentence [failure] to show
  /// if it throws. Returns whether it went through: false also when it was
  /// ignored.
  Future<bool> runDownloadAction(
    Future<void> Function(LibraryActionControls actions) action, {
    required String failure,
  }) async {
    var wentThrough = false;
    await _unlessBusy(() async {
      final message = await downloadActionMessage(
        () => action(_actions),
        failure,
      );
      if (message != null) _effects.showToast(ToastMessage(message));
      wentThrough = message == null;
    });
    return wentThrough;
  }

  Future<void> _unlessBusy(Future<void> Function() action) async {
    if (_busy) return;
    try {
      _setBusy(true);
      await action();
    } finally {
      _setBusy(false);
    }
  }

  void _setBusy(bool busy) {
    _busy = busy;
    if (_ref.mounted) _onBusy(busy);
  }
}
