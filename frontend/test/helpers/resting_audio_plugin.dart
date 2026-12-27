import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;

/// The plugin's player at rest: ready, at the start of its first source, and
/// silent on every stream. A test overrides what it is about.
class RestingAudioPlugin extends Fake implements ja.AudioPlayer {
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
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}
