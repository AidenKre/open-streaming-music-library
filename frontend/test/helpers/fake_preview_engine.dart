import 'dart:async';

import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_engine.dart';
import 'package:frontend/ui/preview_controller.dart';

/// Records every preview input.
class RecordingPreviewControls implements PreviewControls {
  final calls = <String>[];

  @override
  Future<void> playStaged(String itemUuid) async =>
      calls.add('playStaged $itemUuid');

  @override
  Future<void> playLibraryTrack(String trackUuid) async =>
      calls.add('playLibraryTrack $trackUuid');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> resume() async => calls.add('resume');

  @override
  Future<void> close() async => calls.add('close');
}

/// A preview engine whose loads the test completes, recording commands.
class FakePreviewEngine implements PreviewEngine {
  FakePreviewEngine({this.onLoad});

  /// Called when a load is asked for, once the test can complete it.
  final void Function()? onLoad;

  final loads = <Uri>[];
  final _pending = <Completer<Duration?>>[];
  final _transport = StreamController<EngineTransportState>.broadcast();
  final _positions = StreamController<Duration>.broadcast(sync: true);
  int plays = 0;
  int pauses = 0;
  int stops = 0;
  final seeks = <Duration>[];

  /// Every volume it was given, oldest first.
  final volumes = <double>[];
  bool disposed = false;

  /// Completes the oldest pending load.
  void finishLoad(Duration? duration) =>
      _pending.removeAt(0).complete(duration);

  void failLoad() =>
      _pending.removeAt(0).completeError(const PreviewLoadFailed());

  EngineTransportState? _last;

  void emit(EngineTransportState state) {
    _last = state;
    _transport.add(state);
  }

  /// Heard before this returns.
  void emitPosition(Duration position) => _positions.add(position);

  @override
  Future<Duration?> load(Uri uri) {
    loads.add(uri);
    _last = null;
    final load = Completer<Duration?>();
    _pending.add(load);
    onLoad?.call();
    return load.future;
  }

  /// Like just_audio 0.10.5: a finished player that was paused reports
  /// `(true, completed)`, before any seek has moved it.
  @override
  Future<void> play() async {
    plays++;
    if (_last == const EngineTransportState(false, _completed)) {
      emit(const EngineTransportState(true, _completed));
    }
  }

  /// Like just_audio 0.10.5: a finished player still wants to play until it is
  /// paused.
  @override
  Future<void> pause() async {
    pauses++;
    if (_last == const EngineTransportState(true, _completed)) {
      emit(const EngineTransportState(false, _completed));
    }
  }

  static const _completed = EngineProcessingState.completed;

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);

  /// Like just_audio 0.10.5: stopping a finished player reports
  /// `(false, completed)` before it goes idle.
  @override
  Future<void> stop() async {
    stops++;
    if (_last?.processingState == EngineProcessingState.completed) {
      emit(const EngineTransportState(false, EngineProcessingState.completed));
    }
  }

  @override
  Stream<EngineTransportState> get transportStates => _transport.stream;

  @override
  Stream<Duration> get positions => _positions.stream;

  @override
  void dispose() => disposed = true;
}
