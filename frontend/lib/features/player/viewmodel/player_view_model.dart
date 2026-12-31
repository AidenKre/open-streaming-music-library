import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/player/viewmodel/build_player_facts.dart';
import 'package:frontend/features/player/viewmodel/player_commands.dart';
import 'package:frontend/features/player/viewmodel/player_position_view_model.dart';
import 'package:frontend/features/player/viewmodel/player_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/providers/whole_library_provider.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/queue_facts.dart';
import 'package:frontend/services/run_or_tell.dart';
import 'package:riverpod/riverpod.dart';

class PlayerViewModel extends ViewModel<PlayerState> implements PlayerCommands {
  @override
  PlayerState build() {
    final track = ref.watch(currentTrackProvider);
    final processing = ref.watch(
      queuePlayerProvider.select((player) => player.playback.processing),
    );
    final addedByHand = track == null
        ? null
        : ref.watch(currentAddedByHandProvider);
    // Followed for an added track too, so that it is known at the next skip.
    final origin = track == null ? null : ref.watch(queueOriginProvider);
    return PlayerState(
      track: track == null ? null : _trackState(track),
      source: addedByHand == false ? origin : null,
      addedByHand: addedByHand ?? false,
      next: track == null ? null : _nextTrack(),
      nothingPlayingHint: track == null ? _nothingPlayingHint() : null,
      playing: ref.watch(audioPlayWhenReadyProvider),
      loading: switch (processing) {
        EngineProcessingState.loading ||
        EngineProcessingState.buffering => true,
        EngineProcessingState.idle ||
        EngineProcessingState.ready ||
        EngineProcessingState.completed => false,
      },
      shuffleOn: ref.watch(shuffleProvider),
      repeatMode: ref.watch(repeatModeProvider),
      volume: ref.watch(audioVolumeProvider),
      visualizerRuns: ref.watch(
        allowedMotionProvider.select((allowed) => allowed.visualizer),
      ),
    );
  }

  NextTrack? _nextTrack() => switch (ref.watch(nextTrackProvider)) {
    null => null,
    final next => (title: trackTitleOrUnknown(next.title), artist: next.artist),
  };

  PlayerTrack _trackState(TrackUI track) {
    final scope = TrackScope(track);
    final unsupported = ref
        .watch(codecSupportProvider)
        .unsupportedCodecOf(track);
    return PlayerTrack(
      title: trackTitleOrUnknown(track.title),
      artist: track.artist,
      album: track.album,
      coverArtId: track.hasAlbumArt ? track.coverArtId : null,
      length: ref.watch(audioDurationProvider),
      unsupportedCodec: unsupported == null
          ? null
          : unsupportedCodecSentence(unsupported),
      canGoToAlbum: scope.album != null,
      canGoToArtist: scope.artist != null,
    );
  }

  /// Whatever is not known yet gives no hint.
  NothingPlayingHint? _nothingPlayingHint() {
    for (final hint in NothingPlayingHint.values) {
      final holds = _holds(hint);
      if (holds == null) return null;
      if (holds) return hint;
    }
    return null;
  }

  /// Null while it is not known.
  bool? _holds(NothingPlayingHint hint) => switch (hint) {
    NothingPlayingHint.downloadsPlayOffline =>
      ref.watch(offlineModeProvider) ? _hasDownloads : false,
    NothingPlayingHint.libraryLoading => switch (ref
        .watch(libraryCatalogSyncedProvider)
        .value) {
      null => null,
      final synced => !synced,
    },
    NothingPlayingHint.libraryEmpty => switch (ref.watch(
      hasWholeLibraryProvider,
    )) {
      true => ref.watch(_deviceHasNoTracksProvider).value,
      final unknownOrNot => unknownOrNot,
    },
  };

  /// Null while it is not known.
  bool? get _hasDownloads =>
      switch (ref.watch(downloadedStatsProvider).value?.trackCount) {
        null => null,
        final count => count > 0,
      };

  QueuePlayer get _player => ref.read(queuePlayerProvider.notifier);

  SeekCommands get _seek => ref.read(seekCommandsProvider);

  EffectsCommands get _effects => ref.read(effectsCommandsProvider);

  @override
  void togglePlayPause() => unawaited(_player.togglePlayPause());

  @override
  void skipNext() =>
      _orTell(_player.skipNext, "Couldn't go to the next track.");

  @override
  void skipPrevious() =>
      _orTell(_player.skipPrevious, "Couldn't go to the previous track.");

  @override
  void toggleShuffle() =>
      _orTell(_player.toggleShuffle, "Couldn't change Shuffle.");

  @override
  void cycleRepeat() =>
      _orTell(_player.cycleQueueRepeatMode, "Couldn't change Repeat.");

  void _orTell(Future<void> Function() press, String failure) =>
      unawaited(ref.read(runOrTellProvider)(press, failure: failure));

  @override
  void setVolume(double volume) => unawaited(_player.setVolume(volume));

  @override
  void startSeek() => _seek.startSeek();

  @override
  void dragSeek(Duration position) => _seek.dragSeek(position);

  @override
  void releaseSeek() => _seek.releaseSeek();

  // A view that leaves the tree during a drag cancels it after that, when the
  // whole session may be gone.
  @override
  void cancelSeek() {
    if (ref.mounted) _seek.cancelSeek();
  }

  @override
  void tapMiniPlayer() => _effects.open(const OpenPlayer());

  @override
  void pressNowPlaying() => _effects.open(const OpenPlayer());

  @override
  void pressGoToAlbum() {
    if (_trackScope?.album case final album?) _effects.open(OpenAlbum(album));
  }

  @override
  void pressGoToArtist() {
    if (_trackScope?.artist case final artist?) {
      _effects.open(OpenArtist(artist));
    }
  }

  @override
  void pressMore(Rect anchor) {
    final scope = _trackScope;
    if (scope == null) return;
    _effects.open(OpenItemMenu(LibraryItemSubject(scope), anchor));
  }

  TrackScope? get _trackScope => switch (ref.read(currentTrackProvider)) {
    null => null,
    final track => TrackScope(track),
  };
}

/// Follows the track that plays now: until its album is read it has nothing of
/// the album before.
final playerFactsProvider = Provider.autoDispose<PlayerFacts>((ref) {
  final track = ref.watch(currentTrackProvider);
  if (track == null) {
    return const PlayerFacts(format: null, place: null, album: []);
  }
  final (heard, address) = ref.watch(
    playingSoundProvider.select((sound) => (sound?.trackUuid, sound?.address)),
  );
  final album = TrackScope(track).album;
  final summary = album == null
      ? null
      : ref.watch(albumSummaryProvider(album)).value;
  return PlayerFacts(
    format: heardFormat(track, heard == track.uuidId ? address : null),
    place: placeInAlbum(track, summary),
    album: factsOfAlbum(summary),
  );
});

final _deviceHasNoTracksProvider = StreamProvider<bool>(
  (ref) => ref
      .watch(databaseProvider)
      .watchTracks(limit: 1)
      .map((tracks) => tracks.isEmpty),
);

final playerStateProvider = NotifierProvider<PlayerViewModel, PlayerState>(
  PlayerViewModel.new,
);

final playerCommandsProvider = Provider<PlayerCommands>(
  (ref) => ref.watch(playerStateProvider.notifier),
);
