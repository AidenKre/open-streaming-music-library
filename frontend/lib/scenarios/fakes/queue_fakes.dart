import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

const _sessionId = 1;

/// The queue that the approved drawings of the app show, in memory: the tracks
/// that the listener added and the rest of the album, behind the current track
/// and one of the album that has played. Nothing of it sounds.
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
  int _nextId = 101;
  final _changes = StreamController<void>.broadcast();

  List<Override> get overrides => [
    offlineModeProvider.overrideWithBuild((_, _) => false),
    queueFactsRepositoryProvider.overrideWith((ref) {
      ref.onDispose(() => unawaited(_changes.close()));
      return _ScenarioQueueFacts(this);
    }),
    queuePlayerProvider.overrideWith(() => _ScenarioQueuePlayer(this)),
  ];

  int _placeOf(int? id) => _entries.indexWhere((entry) => entry.id == id);

  AudioState get _state {
    final current = _entries.where((it) => it.id == _currentId).firstOrNull;
    if (current == null) return const AudioState();
    final track = current.track;
    return AudioState(
      playback: PlaybackSlice(
        currentTrack: track,
        status: .playing,
        playWhenReady: true,
        position: const Duration(minutes: 1, seconds: 48),
        catalogDuration: Duration(seconds: track.duration!.round()),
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
  Stream<QueueStretch?> watchStretch(
    int sessionId,
    StretchSpan Function() span,
  ) => _queue._watch(() => _queue._stretch(span()));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Changes a [ScenarioQueue] as the player changes the stored one. Only what
/// the queue's page asks for is there.
class _ScenarioQueuePlayer extends QueuePlayer {
  _ScenarioQueuePlayer(this._queue);

  final ScenarioQueue _queue;

  @override
  AudioState build() => _queue._state;

  void _tell() {
    state = _queue._state;
    _queue._changes.add(null);
  }

  @override
  Future<void> skipToTrack(int itemId) async {
    _queue._currentId = itemId;
    _tell();
  }

  @override
  Future<void> removeFromQueue(int itemId) async {
    _queue._entries.removeWhere((entry) => entry.id == itemId);
    _tell();
  }

  @override
  Future<ClearedQueue?> clearManual() async {
    final after = _queue._placeOf(_queue._currentId) + 1;
    final cleared = [
      for (final entry in _queue._entries.skip(after))
        if (entry.isAdded) entry,
    ];
    _queue._entries.removeWhere(cleared.contains);
    _tell();
    return ClearedQueue(
      sessionId: _sessionId,
      entries: [
        for (final entry in cleared)
          (itemId: entry.id, uuid: entry.track.uuidId),
      ],
    );
  }

  @override
  Future<void> restoreCleared(ClearedQueue cleared) async {
    _queue._entries.insertAll(_queue._placeOf(_queue._currentId) + 1, [
      for (final (itemId: _, :uuid) in cleared.entries)
        ScenarioQueue._entry(
          _queue._nextId++,
          sampleLibrary.tracks.firstWhere((track) => track.uuidId == uuid),
          isAdded: true,
        ),
    ]);
    _tell();
  }
}
