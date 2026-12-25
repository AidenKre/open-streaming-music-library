import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/features/player/viewmodel/player_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:riverpod/riverpod.dart';

/// How near the player has to get to the target of a seek to have reached it.
const _reachedWithin = Duration(milliseconds: 1500);

/// The position to show, in whole seconds: the finger's during a drag, the
/// target after its release, else the player's. It is never past the end of the
/// track, and zero while nothing plays.
///
/// The target is given up once the player is within 1.5 s of it, when the seek
/// fails and when another track plays.
class PlayerPositionViewModel extends ViewModel<Duration>
    implements SeekCommands {
  _Drag? _drag;
  _Target? _target;

  @override
  Duration build() => _shown(ref.watch(_playingProvider));

  @override
  void startSeek() {
    final playing = ref.read(_playingProvider);
    if (!isSeekableLength(playing.length)) return;
    _drag = null;
    _drag = _Drag(playing.itemId, heldAt: _shown(playing));
    _show();
  }

  @override
  void dragSeek(Duration position) {
    if (!isSeekableLength(ref.read(_playingProvider).length)) return;
    _drag?.movedTo = position;
    _show();
  }

  @override
  void releaseSeek() {
    final playing = ref.read(_playingProvider);
    final drag = _drag;
    _drag = null;
    final position = drag?.movedTo;
    if (drag != null &&
        position != null &&
        drag.itemId == playing.itemId &&
        isSeekableLength(playing.length)) {
      final target = _Target(
        drag.itemId,
        positionWithin(position, playing.length),
      );
      _target = target;
      unawaited(_seek(target));
    }
    _show();
  }

  @override
  void cancelSeek() {
    _drag = null;
    _show();
  }

  Future<void> _seek(_Target target) async {
    try {
      await ref
          .read(queuePlayerProvider.notifier)
          .seek(target.position, onItemId: target.itemId);
    } catch (error) {
      developer.log('Seek failed', name: 'PlayerPosition', error: error);
      if (identical(_target, target)) _target = null;
    }
    // While no view listens, nothing else tells that the target was reached.
    if (ref.mounted) _show();
  }

  void _show() => state = _shown(ref.read(_playingProvider));

  /// Gives up the drag and the target that no longer apply to [playing].
  Duration _shown(_Playing playing) {
    // The length can turn out shorter than it was during the drag.
    Duration within(Duration position) =>
        positionWithin(position, playing.length);
    if (_drag?.itemId != playing.itemId) _drag = null;
    if (_target case final target?) {
      final isReached =
          (within(target.position) - within(playing.position)).abs() <=
          _reachedWithin;
      if (isReached || target.itemId != playing.itemId) _target = null;
    }
    final shown =
        _drag?.movedTo ??
        _drag?.heldAt ??
        _target?.position ??
        playing.position;
    return Duration(seconds: within(shown).inSeconds);
  }
}

/// A finger on the place in the queue entry [itemId].
class _Drag {
  _Drag(this.itemId, {required this.heldAt});

  final int? itemId;
  final Duration heldAt;

  /// Null until the finger moves.
  Duration? movedTo;
}

/// Where a seek in the queue entry [itemId] goes.
class _Target {
  _Target(this.itemId, this.position);

  final int? itemId;
  final Duration position;
}

typedef _Playing = ({int? itemId, Duration position, Duration? length});

const _Playing _nothing = (itemId: null, position: Duration.zero, length: null);

final _playingProvider = Provider<_Playing>(
  (ref) => ref.watch(
    queuePlayerProvider.select(
      (AudioState player) => player.playback.currentTrack == null
          ? _nothing
          : (
              itemId: player.queue.currentItemId,
              position: player.playback.position,
              length: player.playback.duration,
            ),
    ),
  ),
);

final playerPositionProvider =
    NotifierProvider<PlayerPositionViewModel, Duration>(
      PlayerPositionViewModel.new,
    );

final seekCommandsProvider = Provider<SeekCommands>(
  (ref) => ref.watch(playerPositionProvider.notifier),
);
