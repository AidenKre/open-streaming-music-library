import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'resting_audio_plugin.dart';

/// The plugin's player: it keeps the list it is given and tells where it is in
/// it. When the source it stands on is taken out, it goes on with the one
/// behind that, and without one it has run out.
class PlaylistAudioPlugin extends RestingAudioPlugin {
  var _sources = <ja.UriAudioSource>[];
  final _indices = StreamController<int?>.broadcast(sync: true);
  final _positions = StreamController<Duration>.broadcast(sync: true);
  final _jumps = StreamController<ja.PositionDiscontinuity>.broadcast(
    sync: true,
  );
  final _errors = StreamController<ja.PlayerException>.broadcast(sync: true);
  final _heldMoves = <Completer<void>>[];

  /// What it was told, oldest first.
  final calls = <String>[];

  /// The track that each load starts at, oldest first.
  final loads = <String>[];

  /// The second each seek goes to, oldest first.
  final places = <int>[];

  /// The item of each source it has stood on, oldest first.
  final heard = <Object?>[];
  bool hasRunOut = false;

  /// The calls that are done only once these complete, by their text in
  /// [calls].
  final held = <String, Completer<void>>{};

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

  List<Uri> get addresses => [for (final source in _sources) source.uri];
  List<Object?> get items => [for (final source in _sources) source.tag];
  Uri get playingAddress => _sources[currentIndex!].uri;

  /// The source it stands on breaks.
  void fail([String message = 'broken']) =>
      _errors.add(ja.PlayerException(1, message, currentIndex));

  Future<void> _told(String call) async {
    calls.add(call);
    await held.remove(call)?.future;
  }

  void _standOn(int index) {
    heard.add(_sources[index].tag);
    moveTo(index);
  }

  /// It is on the source at [index], and says so if it was not.
  void moveTo(int? index) {
    if (index != currentIndex) _indices.add(currentIndex = index);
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

  /// Ends the oldest seek or load that is held.
  Future<void> endMove() {
    _heldMoves.removeAt(0).complete();
    return pumpEventQueue();
  }

  Future<void> _move() async {
    if (!holdsMoves) return;
    final held = Completer<void>();
    _heldMoves.add(held);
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
    calls.add('load');
    final sources = [...audioSources.cast<ja.UriAudioSource>()];
    final path = sources[initialIndex ?? 0].uri.pathSegments;
    if (path.length > 1) loads.add(path[1]);
    await _move();
    _sources = sources;
    position = initialPosition ?? Duration.zero;
    _standOn(initialIndex ?? 0);
    return null;
  }

  @override
  Future<void> insertAudioSource(int index, ja.AudioSource source) async {
    await _told('insert $index');
    _sources.insert(index, source as ja.UriAudioSource);
    if (index <= currentIndex!) moveTo(currentIndex! + 1);
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    calls.add('remove $index');
    _sources.removeAt(index);
    if (index < currentIndex!) {
      moveTo(currentIndex! - 1);
    } else if (index == currentIndex) {
      position = Duration.zero;
      if (index < _sources.length) {
        _standOn(index);
      } else {
        hasRunOut = true;
      }
    }
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    final to = position ?? Duration.zero;
    places.add(to.inSeconds);
    await _told('seek ${to.inSeconds} s in $index');
    await _move();
    this.position = to;
    if (index != null) _standOn(index);
  }

  @override
  Future<void> play() async {
    calls.add('play');
    playing = true;
  }

  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> setLoopMode(ja.LoopMode mode) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> dispose() async {
    await _indices.close();
    await _errors.close();
  }
}
