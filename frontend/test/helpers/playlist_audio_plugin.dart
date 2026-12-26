import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'resting_audio_plugin.dart';

/// The plugin's player: it holds a playlist and reports each change of its
/// index.
class PlaylistAudioPlugin extends RestingAudioPlugin {
  final _indices = StreamController<int?>.broadcast(sync: true);
  final _positions = StreamController<Duration>.broadcast(sync: true);
  final _jumps = StreamController<ja.PositionDiscontinuity>.broadcast(
    sync: true,
  );
  final _errors = StreamController<ja.PlayerException>.broadcast(sync: true);
  final _held = <Completer<void>>[];

  /// The track that each load starts at, oldest first.
  final loads = <String>[];

  /// The second each seek goes to, oldest first.
  final places = <int>[];

  /// While set, each seek and load takes until [endMove] ends it.
  bool holdsMoves = false;

  @override
  int? currentIndex;
  @override
  Duration position = Duration.zero;
  @override
  bool playing = false;

  @override
  Stream<int?> get currentIndexStream => _indices.stream;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<ja.PositionDiscontinuity> get positionDiscontinuityStream =>
      _jumps.stream;
  @override
  Stream<ja.PlayerException> get errorStream => _errors.stream;

  void moveTo(int? index) {
    if (index == currentIndex) return;
    currentIndex = index;
    _indices.add(index);
  }

  void tick(Duration at) => _positions.add(position = at);

  /// It reaches the end of its item and plays on at the item at [index].
  void playOnAt(int index) {
    final before = currentIndex;
    if (index == before) position = Duration.zero;
    moveTo(index);
    _jumps.add(
      ja.PositionDiscontinuity(
        ja.PositionDiscontinuityReason.autoAdvance,
        ja.PlaybackEvent(currentIndex: before),
        ja.PlaybackEvent(currentIndex: index),
      ),
    );
  }

  void fail(String message) =>
      _errors.add(ja.PlayerException(1, message, currentIndex));

  /// Ends the oldest seek or load that is held.
  Future<void> endMove() {
    _held.removeAt(0).complete();
    return pumpEventQueue();
  }

  Future<void> _move() async {
    if (!holdsMoves) return;
    final held = Completer<void>();
    _held.add(held);
    await held.future;
  }

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) async {
    final first = audioSources[initialIndex ?? 0] as ja.UriAudioSource;
    final path = first.uri.pathSegments;
    if (path.length > 1) loads.add(path[1]);
    await _move();
    position = initialPosition ?? Duration.zero;
    moveTo(initialIndex);
    return null;
  }

  @override
  Future<void> insertAudioSource(int index, ja.AudioSource source) async {
    if (index <= currentIndex!) moveTo(currentIndex! + 1);
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    if (index < currentIndex!) moveTo(currentIndex! - 1);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    places.add((position ?? Duration.zero).inSeconds);
    await _move();
    this.position = position ?? Duration.zero;
    if (index != null) moveTo(index);
  }

  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> setLoopMode(ja.LoopMode mode) async {}
  @override
  Future<void> setVolume(double volume) async {}
}
