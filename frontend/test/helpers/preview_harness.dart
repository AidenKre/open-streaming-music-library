import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/server_file.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/services/server_binding_gate.dart';

import 'fake_audio_focus.dart';
import 'fake_preview_engine.dart';
import 'recording_queue_player.dart';
import 'run_async_until.dart';
import 'server_binding.dart';
import 'test_container.dart';

/// The real preview player with [focus], a server at `http://srv:1`, and fake
/// engines that are added to [engines] as they are built. The app's volume is
/// that of [queue], and [gate] announces the server check.
List<Override> previewOverrides({
  required AudioFocus focus,
  required List<FakePreviewEngine> engines,
  bool Function()? isOffline,
  Future<bool> Function()? mayAttachToken,
  void Function()? onLoad,
  LocalSourcePolicy? localSources,
  Future<ServerFile?> Function(String trackUuid)? serverFileOf,
  RecordingQueuePlayer? queue,
  AnnouncingGate? gate,
}) => [
  queuePlayerProvider.overrideWith(() => queue ?? RecordingQueuePlayer()),
  serverBindingGateProvider.overrideWithValue(gate ?? AnnouncingGate()),
  audioFocusProvider.overrideWithValue(focus),
  previewSourceUrisProvider.overrideWithValue(
    PreviewSourceUris(
      baseUrl: 'http://srv:1',
      mediaToken: 'mt',
      mayAttachToken: mayAttachToken ?? () async => true,
      isOffline: isOffline ?? () => false,
      localSources: localSources,
      serverFileOf: serverFileOf,
    ),
  ),
  previewEngineFactoryProvider.overrideWithValue(() {
    final engine = FakePreviewEngine(onLoad: onLoad);
    engines.add(engine);
    return engine;
  }),
];

/// A preview player that plays nothing: the test sets its state.
class SettablePreviewPlayer extends PreviewPlayer {
  @override
  PreviewState build() => const PreviewState();

  void show(
    PreviewSource? source,
    PreviewStatus status, {
    Duration? position,
  }) =>
      state = PreviewState(source: source, status: status, position: position);
}

/// A preview that plays at once, and keeps what it was asked for.
class RecordedPreview extends SettablePreviewPlayer {
  final asked = <String>[];
  Completer<void>? _closed;

  /// What is loaded; null while there is no preview.
  PreviewSource? get shown => state.source;

  /// Completes when the preview is closed next.
  Future<void> closed() => (_closed = Completer<void>()).future;

  @override
  Future<void> play(PreviewSource source) async {
    asked.add(switch (source) {
      StagedUploadPreview(:final itemUuid) => 'play file $itemUuid',
      LibraryTrackPreview(:final trackUuid) => 'play track $trackUuid',
    });
    show(source, PreviewStatus.playing);
  }

  @override
  Future<void> pause() async {
    asked.add('pause');
    show(state.source, PreviewStatus.paused);
  }

  @override
  Future<void> resume() async {
    asked.add('resume');
    show(state.source, PreviewStatus.playing);
  }

  @override
  Future<void> seek(Duration requested) async =>
      asked.add('seek ${requested.inSeconds}');

  @override
  Future<void> close() async {
    if (!ref.mounted) return;
    show(null, PreviewStatus.idle);
    _closed?.complete();
    _closed = null;
  }
}

/// The real preview player on engines whose loads the test finishes, with no
/// library that holds the output. What is known of a library track's file is
/// what [serverFileOf] says, if it is given.
class PreviewHarness {
  PreviewHarness({
    this.localSources,
    this.serverFileOf,
    this.overrides = const [],
    RecordingQueuePlayer? queue,
  }) : queue = queue ?? RecordingQueuePlayer() {
    addTearDown(focus.dispose);
  }

  final LocalSourcePolicy? localSources;
  final Future<ServerFile?> Function(String trackUuid)? serverFileOf;
  final List<Override> overrides;

  final focus = AudioFocus(FakeAudioSessionPort(), timer: FakeTimers().create);

  /// The queue player, whose volume is the app's.
  final RecordingQueuePlayer queue;

  /// What the server check says.
  final gate = AnnouncingGate();

  /// Every engine the player built, oldest first.
  final engines = <FakePreviewEngine>[];
  bool offline = false;
  Completer<void>? _load;

  late final ProviderContainer container = testContainer(
    overrides: [
      ...previewOverrides(
        focus: focus,
        engines: engines,
        isOffline: () => offline,
        onLoad: _loadBegan,
        localSources: localSources,
        serverFileOf: serverFileOf,
        queue: queue,
        gate: gate,
      ),
      ...overrides,
    ],
  );

  FakePreviewEngine get engine => engines.last;

  PreviewPlayer get player => container.read(previewPlayerProvider.notifier);

  PreviewState get playerState => container.read(previewPlayerProvider);

  void _loadBegan() {
    _load?.complete();
    _load = null;
  }

  /// Runs [play] and waits until it asked for a file, which is left loading.
  Future<void> startLoading(void Function() play) {
    final load = _load = Completer<void>();
    play();
    return load.future;
  }

  /// Runs [play] and waits until its file, [duration] long, plays.
  Future<void> startPlaying(
    void Function() play, {
    Duration? duration = const Duration(seconds: 30),
  }) async {
    await startLoading(play);
    engine.finishLoad(duration);
    await until(PreviewStatus.playing);
  }

  /// Completes once the player has [status].
  Future<void> until(PreviewStatus status) => waitForEmission<PreviewState>(
    subscribe: (onValue) => container
        .listen(
          previewPlayerProvider,
          (_, next) => onValue(next),
          fireImmediately: true,
        )
        .close,
    matches: (state) => state.status == status,
  );
}
