import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/models/server_file.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_engine.dart';
import 'package:frontend/playback/source_failure_classifier.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/providers/track_server_file_lookup_provider.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:riverpod/riverpod.dart';

/// Where a preview source can be heard ([uri]), or why not ([refusal]).
class PreviewUriResolution {
  const PreviewUriResolution.playable(Uri this.uri, {this.fileVersion})
    : refusal = null;
  const PreviewUriResolution.refused(PreviewStatus this.refusal)
    : uri = null,
      fileVersion = null;
  final Uri? uri;

  /// The version of the track's file that [uri] names, if it names one.
  final int? fileVersion;
  final PreviewStatus? refusal;
}

/// Builds the media-token URI of a preview source, only when the binding
/// gate allows the token to go to this server. Never logs it.
/// A library preview prefers original but follows the device codec rule
/// (`LocalSourcePolicy.streamQualityForCodec`); a staged one never looks up a
/// file.
class PreviewSourceUris {
  PreviewSourceUris({
    required String baseUrl,
    required String? mediaToken,
    required Future<bool> Function() mayAttachToken,
    required bool Function() isOffline,
    LocalSourcePolicy? localSources,
    Future<ServerFile?> Function(String trackUuid)? serverFileOf,
  }) : _baseUrl = baseUrl,
       _mediaToken = mediaToken,
       _mayAttachToken = mayAttachToken,
       _isOffline = isOffline,
       _localSources = localSources ?? LocalSourcePolicy(),
       _serverFileOf = serverFileOf ?? ((_) async => null);

  final LocalSourcePolicy _localSources;
  final Future<ServerFile?> Function(String trackUuid) _serverFileOf;
  final String _baseUrl;
  final String? _mediaToken;
  final Future<bool> Function() _mayAttachToken;
  final bool Function() _isOffline;

  Future<PreviewUriResolution> resolve(PreviewSource source) async {
    if (_isOffline()) {
      return const PreviewUriResolution.refused(PreviewStatus.needsConnection);
    }
    final token = _mediaToken;
    if (token == null || token.isEmpty) {
      return const PreviewUriResolution.refused(PreviewStatus.unavailable);
    }
    if (!await _mayAttachToken()) {
      return const PreviewUriResolution.refused(PreviewStatus.unavailable);
    }
    final file = switch (source) {
      LibraryTrackPreview(:final trackUuid) => await _fileOf(trackUuid),
      StagedUploadPreview() => null,
    };
    return PreviewUriResolution.playable(switch (source) {
      StagedUploadPreview(:final itemUuid) => buildStagedPreviewUri(
        _baseUrl,
        itemUuid,
        mediaToken: token,
      ),
      LibraryTrackPreview(:final trackUuid) => buildTrackStreamUri(
        _baseUrl,
        trackUuid,
        mediaToken: token,
        // The server refuses the address once the track has another file.
        fileVersion: file?.version,
        quality: _localSources.streamQualityForCodec(
          file?.codec,
          originalQuality,
        ),
      ),
    }, fileVersion: file?.version);
  }

  /// What is known of the track's file; a failed lookup is an unknown file
  /// (the original plays, whichever it is), never a failed preview.
  Future<ServerFile?> _fileOf(String trackUuid) async {
    try {
      return await _serverFileOf(trackUuid);
    } catch (error) {
      developer.log('File lookup failed: $error', name: 'PreviewSourceUris');
      return null;
    }
  }
}

final previewSourceUrisProvider = Provider<PreviewSourceUris>((ref) {
  final baseUrl = ref.read(apiClientProvider).baseUrl;
  return PreviewSourceUris(
    baseUrl: baseUrl,
    mediaToken: ref.read(credentialsProvider)?.mediaToken,
    mayAttachToken: () =>
        ref.read(serverBindingGateProvider).whenMaySendTokenTo(baseUrl),
    // Offline, or the server check failed (as playback).
    isOffline: () => ref.read(streamsUnavailableProvider)(),
    localSources: ref.read(localSourcePolicyProvider),
    serverFileOf: ref.read(trackServerFileLookupProvider),
  );
});

/// Builds the preview player's own engine, on demand.
final previewEngineFactoryProvider = Provider<PreviewEngine Function()>(
  (ref) => JustAudioPreviewEngine.create,
);

final previewPlayerProvider = NotifierProvider<PreviewPlayer, PreviewState>(
  PreviewPlayer.new,
);

/// The preview/audition player. Model: it loads and
/// plays one source on its own engine, never a queue row, history click or
/// listen. Every load is generation-cancelled (a new play, a relinquish,
/// close or dispose makes older work a no-op), and output happens only while
/// it holds focus: it acquires from the library first, which pauses and
/// acknowledges, and it stops and acknowledges when the library takes the
/// output back. Closing after it sounded leaves the library paused for the
/// user to resume; closed, paused or refused before it sounded, or failing to
/// load, it hands the output back and the library plays on.
class PreviewPlayer extends Notifier<PreviewState>
    implements AudioFocusOwner, FocusRelinquisher {
  late AudioFocus _focus;
  late PreviewSourceUris _uris;
  late PreviewEngine Function() _newEngine;
  PreviewEngine? _engine;
  StreamSubscription<EngineTransportState>? _engineSub;
  StreamSubscription<Duration>? _positionSub;
  ProviderSubscription<double>? _volumeSub;
  int _generation = 0;
  bool _disposed = false;
  bool _quiesced = false;
  bool _wantPlaying = false;
  bool _loaded = false;
  bool _engineReportsPlaying = false;

  /// The version of the file that the last address named, if it named one.
  int? _fileVersion;

  /// Whether the server can be asked for a newer file: once for each press of
  /// Play, so that files it refuses are not loaded without an end.
  bool _mayAskServer = false;

  /// Whether a pause or a close by the person, a refusal or a failed load gives
  /// the output back to the library, so that the music is never left paused for
  /// a preview that never sounded: true from a hand-over by the library until
  /// this preview produces sound, or until an OS interruption or unplugged
  /// headphones reach it (the library must not start by itself after those).
  bool _handsBack = false;

  /// Set when an OS interruption paused playing preview; a later play,
  /// pause, resume or close clears it, so the user's choice is never undone.
  bool _resumeAfterInterruption = false;

  @override
  PreviewState build() {
    _focus = ref.read(audioFocusProvider);
    _uris = ref.read(previewSourceUrisProvider);
    _newEngine = ref.read(previewEngineFactoryProvider);
    _focus.bind(AudioOutput.preview, this);
    // A loaded address carries the media token, which another server must not
    // get.
    final gateSub = ref.read(serverBindingGateProvider).states.listen((gate) {
      if (mediaTokenActionFor(gate) == MediaTokenAction.releaseAll) {
        unawaited(close());
      }
    });
    ref.onDispose(() {
      unawaited(gateSub.cancel());
      _disposed = true;
      _generation++;
      _wantPlaying = false;
      _disposeEngine();
      _focus.release(AudioOutput.preview, this);
    });
    return const PreviewState();
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  void _set(
    PreviewSource? source,
    PreviewStatus status, {
    Duration? duration,
    Duration? position,
  }) => state = PreviewState(
    source: source,
    status: status,
    duration: duration,
    position: position == null ? null : Duration(seconds: position.inSeconds),
  );

  /// The same preview, in another [status] or at another [position].
  void _update({PreviewStatus? status, Duration? position}) => _set(
    state.source,
    status ?? state.status,
    duration: state.duration,
    position: position ?? state.position,
  );

  void _disposeEngine() {
    unawaited(_engineSub?.cancel());
    _engineSub = null;
    unawaited(_positionSub?.cancel());
    _positionSub = null;
    _volumeSub?.close();
    _volumeSub = null;
    final engine = _engine;
    _engine = null;
    _loaded = false;
    _engineReportsPlaying = false;
    if (engine != null) {
      unawaited(engine.stop());
      engine.dispose();
    }
  }

  PreviewEngine _ensureEngine() {
    final existing = _engine;
    if (existing != null) return existing;
    final engine = _engine = _newEngine();
    // Of the container: a subscription of [ref] pauses while no page listens
    // to the preview, and the slider is on another page.
    _volumeSub = ref.container.listen(
      audioVolumeProvider,
      (_, volume) => unawaited(engine.setVolume(volume)),
      fireImmediately: true,
    );
    _engineSub = engine.transportStates.listen((report) {
      if (_disposed) return;
      _engineReportsPlaying = report.playing;
      // A loaded engine goes idle by itself only when it cannot read on, as
      // when the server has replaced the file.
      if (report.processingState == EngineProcessingState.idle &&
          _loaded &&
          (state.status == PreviewStatus.playing ||
              state.status == PreviewStatus.paused)) {
        _loaded = false;
        _resumeAfterInterruption = false;
        unawaited(
          _failed(
            state.source!,
            from: state.position ?? Duration.zero,
            generation: _generation,
          ),
        );
        return;
      }
      // A stale completed report (an earlier track's end) is ignored unless
      // this preview is playing.
      if (report.processingState == EngineProcessingState.completed &&
          state.status == PreviewStatus.playing) {
        _wantPlaying = false;
        _update(status: PreviewStatus.completed);
      }
    });
    _positionSub = engine.positions.listen((position) {
      // Until the next source is loaded, it is still where the last one was.
      if (!_disposed && _loaded) _update(position: position);
    });
    return engine;
  }

  Future<void> play(PreviewSource source) => _play(source);

  /// Loads [source] and plays it, starting at [from].
  Future<void> _play(
    PreviewSource source, {
    Duration from = Duration.zero,
  }) async {
    if (_quiesced) return;
    _resumeAfterInterruption = false;
    final generation = ++_generation;
    _wantPlaying = true;
    _mayAskServer = true;
    _loaded = false;
    unawaited(_engine?.stop());
    _set(source, PreviewStatus.loading);
    final resolution = await _uris.resolve(source);
    if (!_current(generation)) return;
    final refusal = resolution.refusal;
    if (refusal != null) {
      _endUnplayed(source, refusal);
      return;
    }
    // Paused while its source was still resolving: the output is not taken,
    // so the library keeps playing; Resume starts this preview again.
    if (!_wantPlaying) return;
    // A hand-over from the library starts here: nothing has sounded yet.
    if (_focus.holder != AudioOutput.preview) _handsBack = true;
    final granted = await _focus.acquire(AudioOutput.preview);
    if (!_current(generation)) return;
    if (!granted) {
      // Refused, unless the person paused meanwhile and gave it up.
      if (_wantPlaying) _endUnplayed(source, PreviewStatus.failed);
      return;
    }
    await _load(source, resolution, from: from, generation: generation);
  }

  Future<void> _load(
    PreviewSource source,
    PreviewUriResolution resolution, {
    required Duration from,
    required int generation,
  }) async {
    final engine = _ensureEngine();
    _fileVersion = resolution.fileVersion;
    Duration? duration;
    try {
      duration = await engine.load(resolution.uri!);
    } catch (_) {
      if (_current(generation)) {
        await _failed(source, from: from, generation: generation);
      }
      return;
    }
    if (!_current(generation)) return;
    _loaded = true;
    if (from > Duration.zero) unawaited(engine.seek(from));
    if (!_wantPlaying || _focus.holder != AudioOutput.preview) {
      _set(source, state.status, duration: duration, position: from);
      return;
    }
    _handsBack = false;
    unawaited(engine.play());
    _set(source, PreviewStatus.playing, duration: duration, position: from);
  }

  /// [source] cannot be loaded or read on. One that is to play goes on [from]
  /// there in the file that the server has by now, if that is a newer one.
  Future<void> _failed(
    PreviewSource source, {
    required Duration from,
    required int generation,
  }) async {
    if (_wantPlaying) {
      final newer = await _askForNewerFile(source, generation);
      if (!_current(generation) || !_wantPlaying) return;
      if (newer?.uri != null) {
        unawaited(_engine?.stop());
        return _load(source, newer!, from: from, generation: generation);
      }
    }
    _endUnplayed(source, PreviewStatus.failed);
  }

  /// [source] does not play, for the reason [status], and the end of an
  /// interruption does not start it. If nothing sounded since the hand-over,
  /// the music that it paused plays on.
  void _endUnplayed(PreviewSource source, PreviewStatus status) {
    _wantPlaying = false;
    _resumeAfterInterruption = false;
    _set(source, status);
    if (_handsBack) _focus.handBack(AudioOutput.preview);
  }

  /// The address of the file that the server has of [source], once it is
  /// stored. Null when that is not newer than the refused one, or not known.
  Future<PreviewUriResolution?> _askForNewerFile(
    PreviewSource source,
    int generation,
  ) async {
    final version = _fileVersion;
    if (source is! LibraryTrackPreview || version == null || !_mayAskServer) {
      return null;
    }
    _mayAskServer = false;
    _update(status: PreviewStatus.loading);
    try {
      final (kind: _, :newFile) = await ref
          .read(sourceFailureClassifierProvider)
          .classify(
            trackUuid: source.trackUuid,
            filePath: null,
            streamedVersion: version,
          );
      if (newFile == null || !_current(generation)) return null;
      await ref
          .read(trackSyncProvider.notifier)
          .storeServerFile(source.trackUuid, newFile);
      return _current(generation) ? await _uris.resolve(source) : null;
    } catch (error) {
      developer.log('New file not found: $error', name: 'PreviewPlayer');
      return null;
    }
  }

  /// Pauses. A preview the person pauses before it sounded also gives the
  /// output back (or gives up the hand-over it is waiting for): the library
  /// plays on, and Resume asks for the output again. The pause of an OS
  /// interruption or of unplugged headphones keeps the output
  /// ([_handsBack] is cleared first).
  Future<void> pause() async {
    if (_quiesced) return;
    _resumeAfterInterruption = false;
    _wantPlaying = false;
    final status = state.status;
    // A finished engine is silent. Paused, it would report its end once more
    // when a seek back plays it again.
    if (status != PreviewStatus.completed) unawaited(_engine?.pause());
    if (status == PreviewStatus.playing || status == PreviewStatus.loading) {
      _update(status: PreviewStatus.paused);
    }
    if (_handsBack) _focus.handBack(AudioOutput.preview);
  }

  Future<void> resume() async {
    if (_quiesced) return;
    _resumeAfterInterruption = false;
    final engine = _engine;
    final status = state.status;
    if (engine != null &&
        _loaded &&
        status == PreviewStatus.paused &&
        _focus.holder == AudioOutput.preview) {
      _wantPlaying = true;
      _mayAskServer = true;
      unawaited(engine.play());
      _update(status: PreviewStatus.playing);
      return;
    }
    final source = state.source;
    if (source == null) return;
    // Paused after the output went back to the library: it goes on from where
    // it was, though its source is loaded again.
    final from = status == PreviewStatus.paused ? state.position : null;
    await _play(source, from: from ?? Duration.zero);
  }

  /// Goes to [requested], or to the nearer end of the file. Does nothing unless
  /// a source is loaded. A finished preview plays on, as just_audio does by
  /// itself after a seek.
  Future<void> seek(Duration requested) async {
    final engine = _engine;
    if (engine == null || !_loaded) return;
    final duration = state.duration;
    final position = positionWithin(requested, duration);
    final isToEnd = isSeekableLength(duration) && position == duration;
    unawaited(engine.seek(position));
    final playsOn = state.status == PreviewStatus.completed && !isToEnd;
    if (playsOn) {
      _wantPlaying = true;
      unawaited(engine.play());
    }
    _update(status: playsOn ? PreviewStatus.playing : null, position: position);
  }

  /// Reset participant: closes admission synchronously, cancels
  /// pending loads, stops and disposes the engine and releases the output.
  /// Terminal and idempotent.
  Future<void> quiesce() async {
    _quiesced = true;
    _generation++;
    _wantPlaying = false;
    _resumeAfterInterruption = false;
    _disposeEngine();
    _focus.giveUp(AudioOutput.preview);
    if (!_disposed) state = const PreviewState();
  }

  /// Stops, disposes the engine and gives the output up. After the preview
  /// sounded, the library is left paused for the user to resume; a preview
  /// closed before it sounded gives the output back, and the library plays
  /// on. The stop and the focus hand-back are
  /// immediate; only the state write is deferred a microtask, because a
  /// widget's dispose may call this and Riverpod forbids provider writes
  /// during the build/finalize pass. A play started meanwhile owns the state.
  Future<void> close() async {
    if (_quiesced) return;
    _resumeAfterInterruption = false;
    final generation = ++_generation;
    _wantPlaying = false;
    _disposeEngine();
    if (_handsBack) {
      _focus.handBack(AudioOutput.preview);
    } else {
      _focus.giveUp(AudioOutput.preview);
    }
    await Future<void>.microtask(() {});
    if (_current(generation)) state = const PreviewState();
  }

  @override
  Future<void> relinquishFocus() async {
    if (_quiesced) return;
    _resumeAfterInterruption = false;
    _generation++;
    _wantPlaying = false;
    final status = state.status;
    if (!_disposed &&
        (previewIsActive(status) ||
            status == PreviewStatus.paused ||
            status == PreviewStatus.completed)) {
      _set(
        state.source,
        status == PreviewStatus.completed ? status : PreviewStatus.idle,
        duration: state.duration,
      );
    }
    _loaded = false;
    final engine = _engine;
    if (engine == null) return;
    unawaited(engine.stop());
    if (!_engineReportsPlaying) return;
    await engine.transportStates.firstWhere(
      (report) => !report.playing,
      orElse: () =>
          const EngineTransportState(false, EngineProcessingState.idle),
    );
  }

  @override
  void onInterruptionBegan() {
    if (_quiesced) return;
    _handsBack = false;
    if (!_wantPlaying) return;
    unawaited(pause());
    _resumeAfterInterruption = true;
  }

  @override
  void onInterruptionEnded({required bool shouldResume}) {
    if (_quiesced) return;
    final resume = _resumeAfterInterruption && shouldResume;
    _resumeAfterInterruption = false;
    if (resume) unawaited(this.resume());
  }

  @override
  void onBecameNoisy() {
    if (_quiesced) return;
    _handsBack = false;
    if (_wantPlaying) unawaited(pause());
    _resumeAfterInterruption = false;
  }
}
