import 'dart:async';

import 'package:just_audio/just_audio.dart' as ja;

import 'resting_audio_plugin.dart';

/// The plugin's player: it keeps the list it is given and tells where it is in
/// it. When the source it stands on is taken out, it goes on with the one
/// behind that, and without one it has run out.
class PlaylistAudioPlugin extends RestingAudioPlugin {
  var _sources = <ja.UriAudioSource>[];
  final _indices = StreamController<int?>.broadcast(sync: true);
  final _errors = StreamController<ja.PlayerException>.broadcast(sync: true);

  /// What it was told, oldest first.
  final calls = <String>[];

  /// The item of each source it has stood on, oldest first.
  final heard = <Object?>[];
  bool hasRunOut = false;

  /// The calls that are done only once these complete, by their text in
  /// [calls].
  final held = <String, Completer<void>>{};

  @override
  int? currentIndex;
  @override
  Duration position = Duration.zero;

  List<Uri> get addresses => [for (final source in _sources) source.uri];
  List<Object?> get items => [for (final source in _sources) source.tag];
  Uri get playingAddress => _sources[currentIndex!].uri;

  /// The source it stands on breaks.
  void fail([String message = 'broken']) =>
      _errors.add(ja.PlayerException(0, message, currentIndex));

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

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) async {
    calls.add('load');
    _sources = [...audioSources.cast<ja.UriAudioSource>()];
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
    await _told('seek ${position?.inSeconds} s in $index');
    this.position = position ?? Duration.zero;
    if (index != null) _standOn(index);
  }

  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Stream<int?> get currentIndexStream => _indices.stream;
  @override
  Stream<ja.PlayerException> get errorStream => _errors.stream;
  @override
  Future<void> dispose() async {
    await _indices.close();
    await _errors.close();
  }
}
