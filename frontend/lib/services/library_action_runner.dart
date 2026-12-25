import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

/// Starts library actions for one view model, one at a time: while an action
/// is under way, every other start is ignored. What the user has to know of an
/// action goes to the effects queue as a toast, also when the view model has
/// ended by then.
///
/// A view model keeps one in a `late final` field, so that an action under way
/// still blocks others after `build` has run again, and `build` takes the busy
/// value of its new state from [busy]:
///
/// ```dart
/// late final _runner = LibraryActionRunner(
///   () => ref,
///   onBusy: (_) => state = _currentState(),
/// );
///
/// @override
/// PageState build() {
///   _rows = ref.watch(rowsProvider);
///   return _currentState();
/// }
///
/// PageState _currentState() => PageState(rows: _rows, isBusy: _runner.busy);
/// ```
class LibraryActionRunner {
  /// [ref] gives the view model's current ref: each `build` has a new one.
  /// [onBusy] hears true when an action starts and false when it has ended,
  /// until the view model ends.
  LibraryActionRunner(
    Ref Function() ref, {
    required void Function(bool busy) onBusy,
  }) : _ref = ref,
       _onBusy = onBusy,
       _actions = ref().read(libraryActionsProvider),
       _effects = ref().read(effectsCommandsProvider),
       _log = ref().read(failureLogProvider);

  final Ref Function() _ref;
  final ValueChanged<bool> _onBusy;

  // Read once: an action can end, or be tried again, after the view model has
  // ended.
  final LibraryActionControls _actions;
  final EffectsCommands _effects;
  final FailureLog _log;

  /// Whether an action is under way.
  bool get busy => _busy;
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
        undo: (receipt) => unawaited(_actions.undoPlayNext(receipt)),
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
      _logFailure(error, stack);
      return Failed(error);
    }
  }

  void _logFailure(Object error, StackTrace stack) => _log(
    'Library action failed',
    name: 'LibraryActionRunner',
    error: error,
    stackTrace: stack,
  );

  /// Runs an [action] that gives no outcome, and shows the sentence [failure]
  /// if it throws. Returns whether it went through: false also when it was
  /// ignored.
  Future<bool> runOrTell(
    Future<void> Function(LibraryActionControls actions) action, {
    required String failure,
  }) async {
    var wentThrough = false;
    await _unlessBusy(() async {
      try {
        await action(_actions);
        wentThrough = true;
      } catch (error, stack) {
        _logFailure(error, stack);
        _effects.showToast(ToastMessage(failure));
      }
    });
    return wentThrough;
  }

  /// Downloads the missing tracks of [scope] in the default quality, and tells
  /// that they are queued or, in the sentence [failure] when one is given, that
  /// they could not be.
  Future<void> download(LibraryScope scope, {String? failure}) async {
    final isQueued = await runOrTell(
      (actions) => actions.download(scope),
      failure: failure ?? downloadFailedMessage(scope),
    );
    if (isQueued) {
      _effects.showToast(ToastMessage(downloadQueuedMessage(scope)));
    }
  }

  /// Deletes the downloads of [scope] from this device, and tells only of a
  /// failure.
  Future<void> deleteDownloads(LibraryScope scope) => runOrTell(
    (actions) => actions.deleteDownloads(scope),
    failure: deleteDownloadsFailedMessage(scope),
  );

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
    if (_ref().mounted) _onBusy(busy);
  }
}
