import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

const _sessionId = 1;

/// The queue that the approved drawings of the app show, in memory: the tracks
/// that the listener added and the rest of the album, behind the current track
/// and one of the album that has played. Nothing of it sounds, and no command
/// of the player works: what a run does to the queue and the player it does
/// here.
class ScenarioQueue {
  ScenarioQueue()
    : _entries = [
        _entry(11, _firstOfAlbum),
        _entry(12, sampleLibrary.playing),
        for (final (index, track) in sampleLibrary.addedByListener.indexed)
          _entry(21 + index, track, isAdded: true),
        for (final (index, track) in sampleLibrary.restOfAlbum.indexed)
          _entry(31 + index, track),
      ],
      _currentId = 12;

  /// Without a track, and nothing plays.
  ScenarioQueue.empty() : _entries = [], _currentId = null;

  static final _firstOfAlbum = sampleLibrary.tracks.firstWhere(
    (track) =>
        track.albumId == sampleLibrary.playing.albumId &&
        track.uuidId != sampleLibrary.playing.uuidId &&
        !sampleLibrary.restOfAlbum.contains(track),
  );

  static ({int id, TrackUI track, bool isAdded}) _entry(
    int id,
    TrackUI track, {
    bool isAdded = false,
  }) => (id: id, track: track, isAdded: isAdded);

  /// In play order.
  final List<({int id, TrackUI track, bool isAdded})> _entries;

  int? _currentId;
  bool _isPlaying = true;
  bool _isLoading = false;
  final _changes = StreamController<void>.broadcast();

  List<Override> get overrides => [
    offlineModeProvider.overrideWithBuild((_, _) => false),
    queueFactsRepositoryProvider.overrideWith((ref) {
      ref.onDispose(() => unawaited(_changes.close()));
      return _ScenarioQueueFacts(this);
    }),
    queuePlayerProvider.overrideWithBuild((ref, _) {
      final changes = _changes.stream.listen((_) => ref.invalidateSelf());
      ref.onDispose(() => unawaited(changes.cancel()));
      return _state;
    }),
    playingSoundProvider.overrideWithBuild((ref, _) {
      final current = ref.watch(
        queuePlayerProvider.select((player) => player.queue.currentItemId),
      );
      return current == null ? null : _soundOf(current);
    }),
  ];

  void pause() {
    _isPlaying = false;
    _changes.add(null);
  }

  /// Plays the entry [id], which first has to load.
  void skipTo(int id) {
    _currentId = id;
    _isPlaying = true;
    _isLoading = true;
    _changes.add(null);
  }

  /// What was still loading is there.
  void endLoading() {
    _isLoading = false;
    _changes.add(null);
  }

  /// The file of a track that is on the device, or the stream of the original.
  PlayingSound _soundOf(int id) {
    final track = _entries[_placeOf(id)].track;
    return PlayingSound(
      id: id,
      itemId: id,
      trackUuid: track.uuidId,
      address: track.isDownloaded
          ? Uri.file('/downloads/${track.uuidId}')
          : buildTrackStreamUri('https://music.example', track.uuidId),
    );
  }

  /// The entry of the track with [title].
  int entryCalled(String title) => throw UnimplementedError();

  void remove(int id) {
    _entries.removeWhere((entry) => entry.id == id);
    _changes.add(null);
  }

  /// Takes out what was added, and gives what puts it back.
  void Function() clearAdded() {
    final after = _placeOf(_currentId) + 1;
    final added = [
      for (final entry in _entries.skip(after))
        if (entry.isAdded) entry,
    ];
    _entries.removeWhere(added.contains);
    _changes.add(null);
    return () {
      _entries.insertAll(after, added);
      _changes.add(null);
    };
  }

  int _placeOf(int? id) => _entries.indexWhere((entry) => entry.id == id);

  AudioState get _state {
    final current = _entries.where((it) => it.id == _currentId).firstOrNull;
    if (current == null) return const AudioState();
    final track = current.track;
    return AudioState(
      playback: PlaybackSlice(
        currentTrack: track,
        status: _isPlaying ? .playing : .paused,
        playWhenReady: _isPlaying,
        processing: _isLoading ? .loading : .ready,
        position: _isLoading
            ? Duration.zero
            : const Duration(minutes: 1, seconds: 48),
      ),
      queue: QueueSlice(
        sessionId: _sessionId,
        currentItemId: _currentId,
        currentPlayPosition: _placeOf(_currentId),
        totalCount: _entries.length,
      ),
      shuffle: const ShuffleSlice(shuffleOn: true),
    );
  }

  Stream<T> _watch<T>(T Function() read) async* {
    yield read();
    yield* _changes.stream.map((_) => read());
  }

  QueuedGroup? _groupAfter(int itemId, {required bool isAdded}) {
    final tracks = [
      for (final entry in _entries.skip(_placeOf(itemId) + 1))
        if (entry.isAdded == isAdded) entry.track,
    ];
    if (tracks.isEmpty) return null;
    return (
      count: tracks.length,
      seconds: tracks.fold(0, (sum, track) => sum! + track.duration!),
    );
  }

  QueueStretch? _stretch(StretchSpan span) {
    final places = {
      for (final id in span.anchors)
        if (_placeOf(id) case final place when place >= 0) id: place,
    };
    if (places.isEmpty) return null;
    final start = max(0, places.values.first - span.before);
    final end = min(_entries.length, places.values.first + span.after + 1);
    return (
      places: places,
      entries: [
        for (var place = start; place < end; place++) _trackEntryAt(place),
      ],
      start: start,
      end: end,
      total: _entries.length,
    );
  }

  QueueTrackEntry _trackEntryAt(int place) {
    final (:id, :track, :isAdded) = _entries[place];
    return QueueTrackEntry(
      itemId: id,
      queueType: isAdded ? QueueItemTypes.manual : QueueItemTypes.main,
      canonicalPosition: place,
      playPosition: place,
      uuidId: track.uuidId,
      track: track,
    );
  }
}

/// Reads what the lists show of a [ScenarioQueue].
class _ScenarioQueueFacts implements QueueFactsRepository {
  _ScenarioQueueFacts(this._queue);

  final ScenarioQueue _queue;

  @override
  Stream<TracksToCome?> watchTracksToCome(int sessionId, int itemId) =>
      _queue._watch(
        () => (
          added: _queue._groupAfter(itemId, isAdded: true),
          source: _queue._groupAfter(itemId, isAdded: false),
        ),
      );

  @override
  Stream<QueueOrigin?> watchOrigin(int sessionId) => Stream.value(
    AlbumOrigin(
      sampleLibrary.albums.firstWhere(
        (album) => album.id == sampleLibrary.playing.albumId,
      ),
    ),
  );

  @override
  Stream<bool?> watchAddedByHand(int sessionId, int itemId) => _queue._watch(
    () => _queue._entries.where((it) => it.id == itemId).firstOrNull?.isAdded,
  );

  @override
  Stream<TrackUI?> watchNextTrack(
    int sessionId,
    int itemId, {
    required QueueRepeatMode repeat,
    bool Function(TrackUI track)? playsOffline,
  }) => _queue._watch(
    () => _queue._entries.elementAtOrNull(_queue._placeOf(itemId) + 1)?.track,
  );

  @override
  Stream<QueueStretch?> watchStretch(
    int sessionId,
    StretchSpan Function() span,
  ) => _queue._watch(() => _queue._stretch(span()));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
