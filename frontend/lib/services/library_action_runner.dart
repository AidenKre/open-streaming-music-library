import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/download_manager.dart' show DownloadResult;
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

/// Starts library actions for one view model, one at a time: while an action
/// is under way, every other start but a [tap] is ignored. What the user has
/// to know of an action goes to the effects queue as a toast, also when the
/// view model has ended by then.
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
  /// [onBusy] hears true when an action starts and false when all have ended,
  /// until the view model ends.
  LibraryActionRunner(
    Ref Function() ref, {
    required void Function(bool busy) onBusy,
  }) : _ref = ref,
       _onBusy = onBusy,
       _actions = ref().read(libraryActionsProvider),
       _effects = ref().read(effectsCommandsProvider),
       _log = ref().read(failureLogProvider),
       _prompts = ref().read(promptCommandsProvider),
       _countUnfinished = ref().read(countUnfinishedDownloadsProvider);

  final Ref Function() _ref;
  final ValueChanged<bool> _onBusy;

  // Read once: an action can end, or be tried again, after the view model has
  // ended.
  final LibraryActionControls _actions;
  final EffectsCommands _effects;
  final FailureLog _log;
  final PromptCommands _prompts;
  final Future<int> Function(LibraryScope scope) _countUnfinished;

  /// Whether an action is under way.
  bool get busy => _running > 0;
  int _running = 0;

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
    await _unlessBusy(
      () async => result = await _toldOutcome(action, () => run(action)),
    );
    return result;
  }

  /// As [run], for the song that a tap asks for: it is never ignored, since
  /// the newest request to play is the one that plays.
  Future<PlaybackOutcome> tap(
    Future<PlaybackOutcome> Function(LibraryActionControls actions) action,
  ) async {
    late PlaybackOutcome result;
    await _whileBusy(
      () async => result = await _toldOutcome(action, () => tap(action)),
    );
    return result;
  }

  Future<PlaybackOutcome> _toldOutcome(
    Future<PlaybackOutcome> Function(LibraryActionControls actions) action,
    Future<void> Function() again,
  ) async {
    final outcome = await _outcomeOf(action);
    final toast = playbackOutcomeToast(
      outcome,
      tryAgain: () => unawaited(again()),
      undo: (receipt) => unawaited(_actions.undoPlayNext(receipt)),
    );
    if (toast != null) _effects.showToast(toast);
    return outcome;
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

  /// Downloads the missing tracks of [scope] in the default quality, or every
  /// track that is not on the device in [quality] when one is given. Tells what
  /// became of them or, in the sentence [failure] when one is given, that they
  /// could not be queued. Returns whether they are queued, loading or on the
  /// device by now.
  Future<bool> download(
    LibraryScope scope, {
    String? quality,
    String? failure,
  }) async {
    final failed = failure ?? downloadFailedMessage(scope);
    DownloadResult? result;
    final wentThrough = await runOrTell(
      (actions) async => result = quality == null
          ? await actions.download(scope)
          : await actions.downloadAtQuality(scope, quality),
      failure: failed,
    );
    return wentThrough && _tellDownload(scope, result, failure: failed);
  }

  /// Whether the tracks of [scope] are queued, loading or on the device.
  bool _tellDownload(
    LibraryScope scope,
    DownloadResult? result, {
    required String failure,
  }) {
    _effects.showToast(
      ToastMessage(
        result == null ? failure : downloadResultMessage(scope, result),
      ),
    );
    return result != null;
  }

  /// As [download], for the tracks that [read] gives, in the default quality.
  Future<bool> downloadPicked(Future<List<TrackUI>> Function() read) async {
    var scope = const TracksScope([]);
    final failure = downloadFailedMessage(scope);
    DownloadResult? result;
    final wentThrough = await runOrTell((actions) async {
      scope = TracksScope(await read());
      result = await actions.download(scope);
    }, failure: failure);
    return wentThrough && _tellDownload(scope, result, failure: failure);
  }

  /// Asks before the [count] downloads of [scope] are deleted from this device,
  /// and deletes them once that is confirmed. The question of a collection
  /// names the unfinished downloads that go with them, so it comes once those
  /// are counted, unless [isWanted] then says that nobody waits for it; that
  /// they could not be counted is told in its place.
  Future<void> askToDeleteDownloads(
    LibraryScope scope, {
    required int count,
    bool Function()? isWanted,
  }) async {
    var unfinished = 0;
    if (scope is CollectionScope) {
      final isCounted = await runOrTell(
        (_) async => unfinished = await _countUnfinished(scope),
        failure: deleteDownloadsFailedMessage(scope),
      );
      if (!isCounted) return;
      if (isWanted != null && !isWanted()) return;
    }
    _ask(scope, count: count, unfinished: unfinished);
  }

  /// As [askToDeleteDownloads], for those of the tracks of [read] that are on
  /// this device by then; without any it asks nothing. [onDeleted] is told once
  /// they are deleted.
  Future<void> askToDeletePicked(
    Future<List<TrackUI>> Function() read, {
    required bool Function() isWanted,
    required void Function() onDeleted,
  }) async {
    var scope = const TracksScope([]);
    var unfinished = 0;
    final isRead = await runOrTell((_) async {
      scope = TracksScope([
        for (final track in await read())
          if (track.isDownloaded) track,
      ]);
      if (scope.tracks.isNotEmpty) unfinished = await _countUnfinished(scope);
    }, failure: deleteDownloadsFailedMessage(scope));
    final count = scope.tracks.length;
    if (!isRead || count == 0 || !isWanted()) return;
    _ask(scope, count: count, unfinished: unfinished, onDeleted: onDeleted);
  }

  void _ask(
    LibraryScope scope, {
    required int count,
    required int unfinished,
    void Function()? onDeleted,
  }) {
    Future<void> delete() async {
      if (await deleteDownloads(scope)) onDeleted?.call();
    }

    _prompts.publish(
      deleteDownloadsPrompt(
        count,
        unfinished: unfinished,
        onConfirm: () => unawaited(delete()),
        onCancel: () {},
      ),
    );
  }

  /// Deletes the downloads of [scope] from this device, and tells only of a
  /// failure. Returns whether it went through, as [runOrTell] does.
  Future<bool> deleteDownloads(LibraryScope scope) => runOrTell(
    (actions) => actions.deleteDownloads(scope),
    failure: deleteDownloadsFailedMessage(scope),
  );

  Future<void> _unlessBusy(Future<void> Function() action) async {
    if (!busy) await _whileBusy(action);
  }

  Future<void> _whileBusy(Future<void> Function() action) async {
    try {
      if (_running++ == 0) _tellBusy();
      await action();
    } finally {
      if (--_running == 0) _tellBusy();
    }
  }

  void _tellBusy() {
    if (_ref().mounted) _onBusy(busy);
  }
}
