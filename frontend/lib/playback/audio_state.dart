import 'dart:math';

import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_engine.dart';

enum PlayerStatus {
  idle,
  loading,
  playing,
  paused;

  static PlayerStatus of(EngineTransportState engine) =>
      switch (engine.processingState) {
        EngineProcessingState.loading ||
        EngineProcessingState.buffering => loading,
        EngineProcessingState.completed || EngineProcessingState.idle => idle,
        EngineProcessingState.ready => engine.playing ? playing : paused,
      };
}

class PlaybackSlice {
  final TrackUI? currentTrack;

  /// Presentation summary of the axes below (idle/loading/playing/paused).
  final PlayerStatus status;

  /// Desired-transport axis: did the user ask for audio? Independent
  /// of [processing] (what the engine is doing) and of the lifecycle.
  final bool playWhenReady;

  /// Processing axis.
  final EngineProcessingState processing;
  final Duration position;

  /// The catalog's duration of the current track; null = unknown.
  final Duration? catalogDuration;

  /// The engine-measured duration of the current source; null = unknown.
  final Duration? measuredDuration;
  final double volume;

  /// Nothing sounds, loads or is about to: no queue, or a stopped one.
  bool get isStopped =>
      status == PlayerStatus.idle &&
      processing == EngineProcessingState.idle &&
      !playWhenReady;

  /// Best known duration: measured, else catalog, else unknown (null,
  /// never zero).
  Duration? get duration => measuredDuration ?? catalogDuration;

  const PlaybackSlice({
    this.currentTrack,
    this.status = PlayerStatus.idle,
    this.playWhenReady = false,
    this.processing = EngineProcessingState.idle,
    this.position = Duration.zero,
    this.catalogDuration,
    this.measuredDuration,
    this.volume = 1.0,
  });

  PlaybackSlice copyWith({
    TrackUI? currentTrack,
    PlayerStatus? status,
    bool? playWhenReady,
    EngineProcessingState? processing,
    Duration? position,
    Object? catalogDuration = _unchanged,
    Object? measuredDuration = _unchanged,
    double? volume,
  }) {
    return PlaybackSlice(
      currentTrack: currentTrack ?? this.currentTrack,
      status: status ?? this.status,
      playWhenReady: playWhenReady ?? this.playWhenReady,
      processing: processing ?? this.processing,
      position: position ?? this.position,
      // Pass null to clear (unknown); omit to keep.
      catalogDuration: identical(catalogDuration, _unchanged)
          ? this.catalogDuration
          : catalogDuration as Duration?,
      measuredDuration: identical(measuredDuration, _unchanged)
          ? this.measuredDuration
          : measuredDuration as Duration?,
      volume: volume ?? this.volume,
    );
  }
}

const Object _unchanged = Object();

class QueueSlice {
  final int? sessionId;
  final int? currentItemId;
  final int currentPlayPosition;
  final int totalCount;
  final QueueRepeatMode repeatMode;
  final int queueVersion;

  const QueueSlice({
    this.sessionId,
    this.currentItemId,
    this.currentPlayPosition = 0,
    this.totalCount = 0,
    this.repeatMode = QueueRepeatMode.off,
    this.queueVersion = 0,
  });

  /// How many tracks come after the current one; null without a queue.
  int? get followingCount =>
      sessionId == null ? null : max(0, totalCount - currentPlayPosition - 1);

  QueueSlice copyWith({
    int? sessionId,
    int? currentItemId,
    int? currentPlayPosition,
    int? totalCount,
    QueueRepeatMode? repeatMode,
    int? queueVersion,
  }) {
    return QueueSlice(
      sessionId: sessionId ?? this.sessionId,
      currentItemId: currentItemId ?? this.currentItemId,
      currentPlayPosition: currentPlayPosition ?? this.currentPlayPosition,
      totalCount: totalCount ?? this.totalCount,
      repeatMode: repeatMode ?? this.repeatMode,
      queueVersion: queueVersion ?? this.queueVersion,
    );
  }
}

class ShuffleSlice {
  final bool shuffleOn;

  const ShuffleSlice({this.shuffleOn = false});

  ShuffleSlice copyWith({bool? shuffleOn}) {
    return ShuffleSlice(shuffleOn: shuffleOn ?? this.shuffleOn);
  }
}

class AudioState {
  final PlaybackSlice playback;
  final QueueSlice queue;
  final ShuffleSlice shuffle;

  const AudioState({
    this.playback = const PlaybackSlice(),
    this.queue = const QueueSlice(),
    this.shuffle = const ShuffleSlice(),
  });

  AudioState copyWith({
    PlaybackSlice? playback,
    QueueSlice? queue,
    ShuffleSlice? shuffle,
  }) {
    return AudioState(
      playback: playback ?? this.playback,
      queue: queue ?? this.queue,
      shuffle: shuffle ?? this.shuffle,
    );
  }
}

/// Lifecycle axis: does the playback runtime accept work?
/// Independent of the desired transport and the processing state.
///  * [none]: no live session yet; no request is held back.
///  * [active]: the session is ready; no request is held back.
///  * [stopping]: a quiesce closed admission (requests are dropped);
///    admitted work is settling.
///  * [quiesced]: terminal, admission stays closed; the instance is
///    discarded by the scope rebuild.
/// The wait for the session-ready signal (startup restore and
/// network-backed work) is separate from this axis.
enum PlaybackLifecycle { none, active, stopping, quiesced }
