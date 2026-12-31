import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override, ProviderListenable;
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/queue_facts.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/recording_queue_player.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

/// The player's view models over a player that plays what the test reports and
/// an empty library. Where the queue comes from is not known. What is next in
/// it, whether the library was ever synced, and how many tracks are downloaded,
/// is not known until the test says so.
class PlayerHarness {
  PlayerHarness({
    AudioState playing = const AudioState(),
    AllowedMotion motion = const AllowedMotion(
      rain: true,
      animations: true,
      visualizer: true,
      reduceMotion: ReduceMotion.off,
    ),
    CodecSupport codecs = const CodecSupport.unknown(),
    List<Override> overrides = const [],
  }) : player = RecordingQueuePlayer(playing),
       _motion = testValue(motion) {
    container = testContainer(
      db: db,
      overrides: [
        ...conditions.overrides,
        ...overrides,
        queuePlayerProvider.overrideWith(() => player),
        allowedMotionProvider.overrideWith((ref) => ref.watch(_motion)),
        codecSupportProvider.overrideWithValue(codecs),
        queueOriginProvider.overrideWithValue(null),
        currentAddedByHandProvider.overrideWithValue(null),
        nextTrackProvider.overrideWith((ref) => ref.watch(_next)),
        trackSyncProvider.overrideWith(() => librarySync),
        libraryCatalogSyncedProvider.overrideWith(
          (ref) => switch (ref.watch(_synced)) {
            final known? => known,
            null => Completer<bool>().future,
          },
        ),
      ],
    );
    conditions.attach(container);
    container.listen(queuePlayerProvider, (_, _) {});
    container.listen(libraryCatalogSyncedProvider, (_, _) {});
    container.listen(trackSyncProvider, (_, _) {});
    container.listen(playerStateProvider, (_, next) => newStates.add(next));
    positionView = container.listen(
      playerPositionProvider,
      (_, next) => newPositions.add(next),
    );
  }

  final RecordingQueuePlayer player;
  final db = testDatabase();
  final conditions = ConditionFakes();
  final librarySync = RecordingTrackSync();
  final _synced = testValue<bool?>(null);
  final NotifierProvider<TestValue<AllowedMotion>, AllowedMotion> _motion;
  final _next = testValue<TrackUI?>(null);
  late final ProviderContainer container;

  /// The view that shows the position, until a test closes it.
  late final ProviderSubscription<Duration> positionView;

  /// What the views were told since the start, oldest first.
  final newStates = <PlayerState>[];
  final newPositions = <Duration>[];

  PlayerState get state => container.read(playerStateProvider);

  Duration get position => container.read(playerPositionProvider);

  PlayerCommands get commands => container.read(playerCommandsProvider);

  /// What may move from now on.
  set motion(AllowedMotion allowed) =>
      container.read(_motion.notifier).set(allowed);

  /// Whether a complete library sync was ever done.
  set synced(bool value) => container.read(_synced.notifier).set(value);

  /// The track that a press on Next plays.
  set next(TrackUI track) => container.read(_next.notifier).set(track);

  /// Has the player play [playing], and waits until every provider knows.
  Future<void> report(AudioState playing) {
    player.report(playing);
    return container.pump();
  }

  /// Completes once [provider] has [expected].
  Future<void> until<T>(ProviderListenable<T> provider, T expected) =>
      waitForEmission<T>(
        subscribe: (onValue) => container
            .listen(provider, (_, next) => onValue(next), fireImmediately: true)
            .close,
        matches: (value) => value == expected,
      );
}

/// A track, [length] long as the library says, of which only what is given is
/// known.
TrackUI playerTrack(
  String uuid, {
  String? title,
  String? artist,
  String? album,
  int? coverArtId,
  String? codec,
  Duration? length = const Duration(minutes: 3),
  int? albumId,
  int? artistId,
  int? number,
  int? disc,
  int? sampleRateHz,
  double? bitrateKbps,
  String? downloadedQuality,
  String? filePath,
  String? downloadedCodec,
}) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  title: title,
  artist: artist,
  album: album,
  codec: codec,
  duration: length == null ? null : length.inMilliseconds / 1000,
  bitrateKbps: bitrateKbps,
  sampleRateHz: sampleRateHz,
  albumId: albumId,
  artistId: artistId,
  trackNumber: number,
  discNumber: disc,
  downloadedQuality: downloadedQuality,
  filePath: filePath,
  downloadedCodec: downloadedCodec,
  channels: null,
  hasAlbumArt: coverArtId != null,
  coverArtId: coverArtId,
);

/// The player with [track] as the queue entry [itemId], [measured] long as the
/// engine says.
AudioState playingAt(
  Duration position, {
  TrackUI? track,
  int itemId = 1,
  Duration? measured,
  bool playWhenReady = true,
  EngineProcessingState processing = EngineProcessingState.ready,
}) => AudioState(
  playback: PlaybackSlice(
    currentTrack: track ?? playerTrack('first'),
    status: PlayerStatus.of(EngineTransportState(playWhenReady, processing)),
    playWhenReady: playWhenReady,
    processing: processing,
    position: position,
    measuredDuration: measured,
  ),
  queue: QueueSlice(sessionId: 1, currentItemId: itemId, totalCount: 2),
);
