import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:riverpod/riverpod.dart';

import '../../../helpers/library_seed.dart';
import '../player_harness.dart';

void main() {
  _stateTests();
  _loadingTests();
  _codecTests();
  _commandTests();
  _goneTests();
  _destinationTests();
  _nothingPlayingTests();
  _unsettledSyncTests();
}

void _stateTests() {
  test('the state has what is known of the track and the transport', () {
    final harness = PlayerHarness(
      motion: const AllowedMotion(
        rain: false,
        animations: false,
        visualizer: true,
        reduceMotion: ReduceMotion.off,
      ),
      playing: AudioState(
        playback: PlaybackSlice(
          currentTrack: playerTrack(
            'first',
            title: 'Teardrop',
            artist: 'Massive Attack',
            album: 'Mezzanine',
            coverArtId: 7,
            length: const Duration(seconds: 330),
          ),
          status: PlayerStatus.playing,
          playWhenReady: true,
          processing: EngineProcessingState.ready,
          measuredDuration: const Duration(seconds: 331),
          volume: 0.3,
        ),
        queue: const QueueSlice(
          currentItemId: 1,
          repeatMode: QueueRepeatMode.one,
        ),
        shuffle: const ShuffleSlice(shuffleOn: true),
      ),
    );

    expect(
      harness.state,
      const PlayerState(
        track: PlayerTrack(
          title: 'Teardrop',
          artist: 'Massive Attack',
          album: 'Mezzanine',
          coverArtId: 7,
          length: Duration(seconds: 331),
          unsupportedCodec: null,
          canGoToAlbum: false,
          canGoToArtist: false,
        ),
        source: null,
        addedByHand: false,
        next: null,
        nothingPlayingHint: null,
        playing: true,
        loading: false,
        shuffleOn: true,
        repeatMode: QueueRepeatMode.one,
        volume: 0.3,
        visualizerRuns: true,
      ),
    );
    expect(harness.state.track!.canSeek, isTrue);
  });

  test('what is not known of the track is null, but for its title', () async {
    final harness = PlayerHarness(
      motion: const AllowedMotion(
        rain: true,
        animations: true,
        visualizer: false,
        reduceMotion: ReduceMotion.off,
      ),
      playing: playingAt(
        Duration.zero,
        track: playerTrack('first', length: null),
      ),
    );

    expect(
      harness.state.track,
      const PlayerTrack(
        title: 'Unknown track',
        artist: null,
        album: null,
        coverArtId: null,
        length: null,
        unsupportedCodec: null,
        canGoToAlbum: false,
        canGoToArtist: false,
      ),
    );
    expect(harness.state.visualizerRuns, isFalse);

    await harness.report(const AudioState());
    expect(harness.state.track, isNull);
  });
}

void _loadingTests() {
  test('the engine decides loading, the user decides playing', () async {
    final harness = PlayerHarness();
    Future<({bool playing, bool loading})> shown(
      EngineProcessingState processing, {
      required bool playWhenReady,
    }) async {
      await harness.report(
        playingAt(
          Duration.zero,
          processing: processing,
          playWhenReady: playWhenReady,
        ),
      );
      return (playing: harness.state.playing, loading: harness.state.loading);
    }

    for (final processing in [
      EngineProcessingState.loading,
      EngineProcessingState.buffering,
    ]) {
      for (final wanted in [true, false]) {
        expect(
          await shown(processing, playWhenReady: wanted),
          (playing: wanted, loading: true),
          reason: '$processing, play wanted: $wanted',
        );
      }
    }
    expect(await shown(EngineProcessingState.ready, playWhenReady: true), (
      playing: true,
      loading: false,
    ));
    expect(await shown(EngineProcessingState.ready, playWhenReady: false), (
      playing: false,
      loading: false,
    ));
  });
}

void _codecTests() {
  test('a track this device cannot decode has the name of its codec, also a '
      'download while offline', () async {
    final harness = PlayerHarness(
      codecs: const CodecSupport({AudioCodecFamily.mp3}),
      playing: playingAt(
        Duration.zero,
        track: playerTrack('first', codec: 'flac'),
      ),
    );
    expect(harness.state.track!.unsupportedCodec, 'FLAC');

    harness.conditions.offline = true;
    await harness.report(
      playingAt(
        Duration.zero,
        track: playerTrack(
          'second',
          codec: 'mp3',
          filePath: 'second.flac',
          downloadedCodec: 'flac',
        ),
        itemId: 2,
      ),
    );
    expect(harness.state.track!.unsupportedCodec, 'FLAC');

    await harness.report(
      playingAt(
        Duration.zero,
        track: playerTrack('third', codec: 'mp3'),
        itemId: 3,
      ),
    );
    expect(harness.state.track!.unsupportedCodec, isNull);
  });
}

void _commandTests() {
  final commands = <String, void Function(PlayerCommands)>{
    'toggle': (player) => player.togglePlayPause(),
    'next': (player) => player.skipNext(),
    'previous': (player) => player.skipPrevious(),
    'shuffle': (player) => player.toggleShuffle(),
    'repeat': (player) => player.cycleRepeat(),
    'volume 0.3': (player) => player.setVolume(0.3),
  };
  test('each transport command reaches the player once', () {
    final harness = PlayerHarness(playing: playingAt(Duration.zero));
    for (final MapEntry(key: call, value: send) in commands.entries) {
      harness.player.calls.clear();
      send(harness.commands);
      expect(harness.player.calls, [call]);
    }
  });
}

void _goneTests() {
  test('a drag that is cancelled once the session is gone does nothing', () {
    final harness = PlayerHarness(
      playing: playingAt(const Duration(seconds: 10)),
    );
    final commands = harness.commands
      ..startSeek()
      ..dragSeek(const Duration(seconds: 40));
    harness.container.dispose();

    commands.cancelSeek();
    expect(harness.player.calls, isEmpty);
  });
}

void _destinationTests() {
  const anchor = Rect.fromLTWH(12, 34, 56, 78);
  List<Effect> effects(PlayerHarness harness) => [
    for (final queued in harness.container.read(effectsQueueProvider))
      queued.effect,
  ];

  test('the mini player and Now playing open the player', () {
    final harness = PlayerHarness(playing: playingAt(Duration.zero));

    harness.commands.tapMiniPlayer();
    expect(effects(harness), const [DestinationEffect(OpenPlayer())]);

    harness.commands.pressNowPlaying();
    expect(effects(harness), const [
      DestinationEffect(OpenPlayer()),
      DestinationEffect(OpenPlayer()),
    ]);
  });

  test('More opens the item menu of the track that plays by then', () async {
    final harness = PlayerHarness();
    harness.commands.pressMore(anchor);
    expect(effects(harness), isEmpty, reason: 'nothing plays');

    final second = playerTrack('second');
    await harness.report(playingAt(Duration.zero));
    await harness.report(playingAt(Duration.zero, track: second, itemId: 2));
    harness.commands.pressMore(anchor);

    expect(effects(harness), [
      DestinationEffect(
        OpenItemMenu(LibraryItemSubject(TrackScope(second)), anchor),
      ),
    ]);
  });
}

void _nothingPlayingTests() {
  test('no hint is given on what is not known yet', () {
    final harness = PlayerHarness();
    expect(harness.state.nothingPlayingHint, isNull);

    harness.conditions.offline = true;
    expect(harness.state.nothingPlayingHint, isNull);

    harness.synced = false;
    expect(
      harness.state.nothingPlayingHint,
      isNull,
      reason: 'offline, and whether anything is downloaded is not known',
    );

    harness.conditions.offline = false;
    harness.synced = true;
    expect(
      harness.state.nothingPlayingHint,
      isNull,
      reason: 'whether the library has tracks is not read yet',
    );
  });

  test('before a sync, a device without songs is told that the library has '
      'not synced yet', () async {
    final harness = PlayerHarness();
    final hint = playerStateProvider.select((s) => s.nothingPlayingHint);
    harness.synced = false;
    expect(harness.state.nothingPlayingHint, isNull, reason: 'songs not read');

    await harness.until(hint, NothingPlayingHint.libraryNotSynced);
    expect(
      harness.state.nothingPlayingHint!.sentence,
      'Your library has not synced to this device yet.',
    );
    expect(
      harness.state.nothingPlayingHint!.short,
      'Your library has not synced yet',
    );

    harness.conditions.offline = true;
    expect(
      harness.state.nothingPlayingHint,
      isNull,
      reason: 'offline, and whether anything is downloaded is not known',
    );
  });

  test('the hint on a library that has not synced goes with its first songs, '
      'while the sync still runs', () async {
    final harness = PlayerHarness();
    final hint = playerStateProvider.select((s) => s.nothingPlayingHint);
    harness.librarySync.set(const TrackSyncState(library: SyncingLine()));
    harness.synced = false;
    await harness.until(hint, NothingPlayingHint.libraryNotSynced);

    await seedLibrary(harness.db, _oneSong);
    await harness.until(hint, null);
  });

  test('the library loads, then is empty, then has music', () async {
    final harness = PlayerHarness();
    final hint = playerStateProvider.select((s) => s.nothingPlayingHint);
    harness.conditions.downloadedTracks = 0;

    harness.synced = false;
    await harness.until(hint, NothingPlayingHint.libraryNotSynced);

    harness.synced = true;
    await harness.until(hint, NothingPlayingHint.libraryEmpty);
    harness.conditions.offline = true;
    expect(
      harness.state.nothingPlayingHint,
      NothingPlayingHint.libraryEmpty,
      reason: 'offline, but nothing is downloaded',
    );

    harness.conditions.offline = false;
    await seedLibrary(harness.db, _oneSong);
    await harness.until(hint, null);
  });

  test('offline, downloaded music comes before a library that loads', () async {
    final harness = PlayerHarness();
    final hint = playerStateProvider.select((s) => s.nothingPlayingHint);
    harness.synced = false;
    harness.conditions.downloadedTracks = 1;
    await harness.until(hint, NothingPlayingHint.libraryNotSynced);

    harness.conditions.offline = true;
    expect(
      harness.state.nothingPlayingHint,
      NothingPlayingHint.downloadsPlayOffline,
    );

    harness.synced = true;
    expect(
      harness.state.nothingPlayingHint,
      NothingPlayingHint.downloadsPlayOffline,
    );

    await harness.report(playingAt(Duration.zero));
    expect(harness.state.nothingPlayingHint, isNull, reason: 'a track plays');
  });
}

const _oneSong = [
  SeedTrack(uuid: 't1', title: 'One', artistId: 1, artist: 'A'),
];

void _unsettledSyncTests() {
  test('an empty library is no reason while a later sync runs or after it '
      'failed', () async {
    final harness = PlayerHarness();
    final hint = playerStateProvider.select((s) => s.nothingPlayingHint);
    harness.synced = true;
    await harness.until(hint, NothingPlayingHint.libraryEmpty);

    harness.librarySync.set(const TrackSyncState(library: SyncingLine()));
    expect(harness.state.nothingPlayingHint, isNull);

    harness.librarySync.set(const TrackSyncState(library: SyncFailedLine()));
    expect(harness.state.nothingPlayingHint, isNull);

    harness.librarySync.set(const TrackSyncState());
    await harness.until(hint, NothingPlayingHint.libraryEmpty);
  });
}
