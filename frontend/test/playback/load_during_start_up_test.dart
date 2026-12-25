// Songs loaded while the plugin's native player is still starting up.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:just_audio/just_audio.dart' as ja;

void main() {
  _tapTests();
  _stopTests();
}

/// The plugin's player as just_audio 0.10.5 starts it: the first load starts
/// the native player. A load or a stop during that makes the start fail, and
/// with it every load that waits for it, until a stop has reset the player.
class _StartingPlugin extends Fake implements ja.AudioPlayer {
  Completer<void>? _start;
  bool _startBroken = false;
  int _loadRequest = 0;
  int loadCalls = 0;

  /// When set, a stop ends only once this does.
  Completer<void>? heldStop;

  /// The ids of the tracks the native player holds, once it has any.
  List<String>? held;
  bool _playing = false;

  /// Whether sound comes out.
  bool get sounds => _playing && held != null;

  /// The native player is up.
  Future<void> startUp() {
    _start!.complete();
    return pumpEventQueue();
  }

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) async {
    loadCalls++;
    final request = ++_loadRequest;
    var start = _start;
    if (start == null) {
      start = _start = Completer<void>();
      _startBroken = false;
    } else if (!start.isCompleted) {
      _startBroken = true;
    }
    await start.future;
    if (_startBroken || request != _loadRequest || start != _start) {
      throw ja.PlayerInterruptedException('Loading interrupted');
    }
    held = [
      for (final source in audioSources)
        (source as ja.UriAudioSource).uri.pathSegments[1],
    ];
    return null;
  }

  @override
  Future<void> stop() async {
    _playing = false;
    held = null;
    final start = _start;
    _start = null;
    if (start != null && !start.isCompleted) start.complete();
    await heldStop?.future;
  }

  @override
  Future<void> play() async => _playing = true;
  @override
  Future<void> setLoopMode(ja.LoopMode mode) async {}
  @override
  int? get currentIndex => 0;
  @override
  Duration get position => Duration.zero;
  @override
  Duration? get duration => null;
  @override
  double get speed => 1;
  @override
  bool get playing => _playing;
  @override
  ja.ProcessingState get processingState =>
      held == null ? ja.ProcessingState.idle : ja.ProcessingState.ready;
  @override
  Stream<int?> get currentIndexStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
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

/// An engine over a plugin that is not up yet, and what its loads came to.
(JustAudioEngine, _StartingPlugin, List<EngineLoadOutcome>) _engine() {
  final plugin = _StartingPlugin();
  final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server');
  addTearDown(engine.dispose);
  final outcomes = <EngineLoadOutcome>[];
  engine.loadEvents.listen((event) => outcomes.add(event.outcome));
  return (engine, plugin, outcomes);
}

/// The song number [itemId] is tapped.
Future<void> _tap(JustAudioEngine engine, int itemId) => engine.setSeed(
  [
    QueuePlaybackEntry(
      itemId: itemId,
      queueType: QueueItemTypes.main,
      canonicalPosition: 0,
      playPosition: 0,
      uuidId: 'song$itemId',
    ),
  ],
  currentItemId: itemId,
  autoPlay: true,
);

void _tapTests() {
  for (final songs in const [2, 3]) {
    test('of $songs songs tapped during the start the last one is loaded and '
        'plays', () async {
      final (engine, plugin, outcomes) = _engine();
      for (var song = 1; song <= songs; song++) {
        await _tap(engine, song);
        await pumpEventQueue();
      }
      await plugin.startUp();
      await plugin.startUp();
      expect(plugin.held, ['song$songs']);
      expect(plugin.sounds, isTrue);
      expect(outcomes, [
        for (var song = 1; song < songs; song++) EngineLoadOutcome.superseded,
        EngineLoadOutcome.loaded,
      ]);
    });
  }
}

void _stopTests() {
  test('a Stop after the second song ends its load for good, also when it '
      'comes as that is tried again', () async {
    final (engine, plugin, outcomes) = _engine();
    await _tap(engine, 1);
    await pumpEventQueue();
    await _tap(engine, 2);
    await pumpEventQueue();
    await plugin.startUp();
    expect(plugin.loadCalls, 3, reason: 'it is tried again');

    await engine.stop();
    await pumpEventQueue();
    expect(plugin.loadCalls, 3);
    expect(plugin.sounds, isFalse);
    expect(outcomes.last, EngineLoadOutcome.interrupted);

    await _tap(engine, 3);
    await pumpEventQueue();
    await engine.stop();
    await pumpEventQueue();
    expect(plugin.loadCalls, 4, reason: 'the load a Stop ended is over');
    expect(plugin.held, isNull);
    expect(plugin.sounds, isFalse);

    await _tap(engine, 4);
    await pumpEventQueue();
    await _tap(engine, 5);
    await pumpEventQueue();
    final reset = plugin.heldStop = Completer<void>();
    await plugin.startUp();
    await engine.stop();
    reset.complete();
    await pumpEventQueue();
    expect(plugin.loadCalls, 6, reason: 'stopped before it was tried again');
    expect(plugin.sounds, isFalse);
    expect(outcomes.last, EngineLoadOutcome.interrupted);
  });
}
