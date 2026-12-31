import 'dart:async';

import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

/// Shown when a Clear could not be stored.
const _clearFailedMessage = "Couldn't clear the added tracks.";

/// Shown when the Undo of a Clear could not be stored.
String _undoClearFailedMessage(int count) => count == 1
    ? "Couldn't undo. The track stays cleared."
    : "Couldn't undo. The tracks stay cleared.";

/// What the user does to the queue. Each command can end, or be undone or tried
/// again, after the view model that gave it has ended. Unlike those of a
/// `LibraryActionRunner`, none keeps another from starting: the player takes
/// them one after the other.
class QueueEdits {
  QueueEdits(Ref ref)
    : _player = ref.read(queuePlayerProvider.notifier),
      _requests = ref.read(playbackRequestsProvider),
      _effects = ref.read(effectsCommandsProvider),
      _log = ref.read(failureLogProvider);

  final QueuePlayer _player;
  final PlaybackRequests _requests;
  final EffectsCommands _effects;
  final FailureLog _log;

  bool _isClearing = false;

  Future<void> play(int entryId) => _orTell(
    () async {
      final outcome = await _requests.playEntry(entryId);
      final message = playbackOutcomeMessage(outcome);
      if (message != null) _effects.showToast(ToastMessage(message));
    },
    failure: (error) => playbackOutcomeToast(
      Failed(error),
      tryAgain: () => unawaited(play(entryId)),
      undo: (_) {},
    ),
  );

  Future<void> remove(int entryId) => _orTell(
    () => _player.removeFromQueue(entryId),
    failure: (_) => const ToastMessage(removeFromQueueFailedMessage),
  );

  /// Ignored while an earlier one is under way.
  Future<void> clear() async {
    if (_isClearing) return;
    _isClearing = true;
    await _orTell(() async {
      final cleared = await _player.clearManual();
      if (cleared != null) _effects.showToast(_clearedToast(cleared));
    }, failure: (_) => const ToastMessage(_clearFailedMessage));
    _isClearing = false;
  }

  ToastMessage _clearedToast(ClearedQueue cleared) {
    final count = cleared.entries.length;
    return ToastMessage(
      '${countText(count, '1 added track', 'added tracks')} cleared.',
      action: ToastAction(
        .undo,
        onPressed: () => unawaited(
          _orTell(
            () => _player.restoreCleared(cleared),
            failure: (_) => ToastMessage(_undoClearFailedMessage(count)),
          ),
        ),
      ),
    );
  }

  Future<void> _orTell(
    Future<void> Function() edit, {
    required ToastMessage? Function(Object error) failure,
  }) async {
    try {
      await edit();
    } catch (error, stack) {
      _log(
        'Queue action failed',
        name: 'QueueEdits',
        error: error,
        stackTrace: stack,
      );
      if (failure(error) case final toast?) _effects.showToast(toast);
    }
  }
}
