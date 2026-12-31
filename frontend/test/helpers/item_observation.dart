import 'package:frontend/playback/playback_engine.dart';

/// What the engine reports while queue entry [item], the track `t<item>`, is
/// ready at [position].
PlaybackObservation itemObservation({
  required int sequence,
  required Duration position,
  int item = 1,
  Duration? duration = const Duration(seconds: 200),
  bool playing = true,
  EngineProcessingState state = EngineProcessingState.ready,
  PlaybackTransitionCause? cause,
}) => PlaybackObservation(
  runtimeId: 1,
  sequence: sequence,
  playlistRevision: 1,
  source: EngineSourceIdentity(
    sourceId: item * 10,
    sessionId: 1,
    itemId: item,
    trackUuid: 't$item',
  ),
  position: position,
  duration: duration,
  playing: playing,
  processingState: state,
  transitionCause: cause,
  rate: 1.0,
  uncertain: false,
);
