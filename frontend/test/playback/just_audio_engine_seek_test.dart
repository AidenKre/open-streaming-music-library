import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:just_audio/just_audio.dart' as ja;

void main() {
  _waitingSeekTests();
}

/// The plugin's player, whose seeks each take until the test ends them.
class _SlowPlugin extends Fake implements ja.AudioPlayer {
  /// The places it was sent to, in seconds, oldest first.
  final places = <int>[];
  final _running = <Completer<void>>[];

  Future<void> endSeek() {
    _running.removeAt(0).complete();
    return pumpEventQueue();
  }

  @override
  Future<void> seek(Duration? position, {int? index}) {
    places.add(position!.inSeconds);
    _running.add(Completer<void>());
    return _running.last.future;
  }

  @override
  int? get currentIndex => 0;
  @override
  Duration get position => Duration.zero;
  @override
  Duration? get duration => null;
  @override
  double get speed => 1;
  @override
  bool get playing => false;
  @override
  ja.ProcessingState get processingState => ja.ProcessingState.ready;
  @override
  Stream<int?> get currentIndexStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<ja.PositionDiscontinuity> get positionDiscontinuityStream =>
      const Stream.empty();
  @override
  Stream<ja.PlayerException> get errorStream => const Stream.empty();
  @override
  Stream<ja.PlayerState> get playerStateStream => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

void _waitingSeekTests() {
  test('of the seeks that wait for a slow one only the last is made, and one '
      'after it is made too', () async {
    final plugin = _SlowPlugin();
    final engine = JustAudioEngine(plugin);
    addTearDown(engine.dispose);
    for (final seconds in [10, 15, 20, 25]) {
      await engine.seek(Duration(seconds: seconds));
      await pumpEventQueue();
    }
    expect(plugin.places, [10]);

    await plugin.endSeek();
    expect(plugin.places, [10, 25]);
    await plugin.endSeek();
    expect(plugin.places, [10, 25]);

    await engine.seek(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(plugin.places, [10, 25, 5]);
  });
}
