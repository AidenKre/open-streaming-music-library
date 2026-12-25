import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/sound_levels/playing_levels.dart';
import 'package:frontend/services/sound_levels/sound_levels.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_playback_engine.dart';
import '../../helpers/fake_sound_levels.dart';
import '../../helpers/recording_queue_player.dart';
import '../../helpers/test_container.dart';

Duration _s(int seconds) => Duration(seconds: seconds);

PlayingSound _sound(int id, {int itemId = 7}) => PlayingSound(
  id: id,
  itemId: itemId,
  trackUuid: 'track-$itemId',
  address: Uri.parse('http://server/tracks/track-$itemId/stream'),
);

class _MayDraw extends Notifier<bool> {
  @override
  bool build() => true;

  void set(bool value) => state = value;
}

final _mayDrawProvider = NotifierProvider<_MayDraw, bool>(_MayDraw.new);

/// The player and the source around the levels, all made up.
class _Scope {
  _Scope({bool withSource = true}) {
    container = testContainer(
      overrides: [
        capabilitiesProvider.overrideWithValue(iPhoneDevice),
        playbackEngineProvider.overrideWithValue(engine),
        queuePlayerProvider.overrideWith(() => player),
        allowedMotionProvider.overrideWith(
          (ref) => AllowedMotion(
            rain: true,
            animations: true,
            visualizer: ref.watch(_mayDrawProvider),
            reduceMotion: ReduceMotion.off,
          ),
        ),
        if (withSource) soundLevelsProvider.overrideWithValue(source),
      ],
    );
    addTearDown(engine.dispose);
    container.read(queuePlayerProvider);
  }

  final engine = FakePlaybackEngine();
  final player = RecordingQueuePlayer();
  final source = FakeSoundLevels();
  late final ProviderContainer container;

  LevelBuffer get levels => container.read(playingLevelsProvider);

  /// The level of every band at [seconds]; null while it is unknown.
  double? levelAt(int seconds) => levels.at(_s(seconds))?.levels.first;

  ProviderSubscription<LevelBuffer> read() =>
      container.listen(playingLevelsProvider, (_, _) {});

  /// The queue is at [itemId], in the transport [status].
  Future<void> queueAt(
    int? itemId, [
    PlayerStatus status = PlayerStatus.playing,
  ]) {
    player.report(
      AudioState(
        playback: PlaybackSlice(status: status),
        queue: QueueSlice(currentItemId: itemId),
      ),
    );
    return container.pump();
  }

  Future<void> engineAt(PlayingSound sound, int seconds) {
    engine.emitPlayingSound(sound, position: _s(seconds));
    return container.pump();
  }

  Future<void> mayDraw(bool value) {
    container.read(_mayDrawProvider.notifier).set(value);
    return container.pump();
  }

  Future<void> inFront(bool value) {
    container.read(appIsInFrontProvider.notifier).changed(value);
    return container.pump();
  }
}

/// Sound 1 of item 7 plays at 42 s and is read; the levels at 42 s are 0.5.
Future<(_Scope, ProviderSubscription<LevelBuffer>)> _playing() async {
  final scope = _Scope();
  await scope.engineAt(_sound(1), 42);
  await scope.queueAt(7);
  final reader = scope.read();
  scope.source.send(1, _s(42), 0.5);
  expect(scope.levelAt(42), 0.5);
  expect(scope.source.calls, ['follow 1 at 42 s']);
  scope.source.calls.clear();
  return (scope, reader);
}

void _readers() {
  test(
    'the first reader starts the source and the last one stops it',
    () async {
      final (scope, first) = await _playing();
      final second = scope.read();
      first.close();
      await scope.container.pump();
      expect(scope.source.calls, isEmpty);
      second.close();
      await scope.container.pump();
      expect(scope.source.calls, ['stop']);
      scope.read();
      expect(scope.source.calls, ['stop', 'follow 1 at 42 s']);
      expect(scope.levelAt(42), isNull);
    },
  );

  test('a reader that stands still, as off screen, reads nothing', () async {
    final (scope, reader) = await _playing();
    reader.pause();
    expect(scope.source.calls, ['stop']);
    await scope.engineAt(_sound(2, itemId: 8), 3);
    await scope.queueAt(8);
    expect(scope.source.calls, ['stop']);
    reader.resume();
    expect(scope.levelAt(42), isNull, reason: 'of the track before');
    await scope.container.pump();
    expect(scope.source.calls, ['stop', 'follow 2 at 3 s']);
    expect(scope.levelAt(42), isNull);
  });
}

void _conditions() {
  for (final (name, set) in [
    ('the app in the background', (_Scope scope, bool on) => scope.inFront(on)),
    ('the visualizer not allowed', (_Scope s, bool on) => s.mayDraw(on)),
  ]) {
    test('$name stops the source and forgets the levels', () async {
      final (scope, _) = await _playing();
      await set(scope, false);
      expect(scope.source.calls, ['stop']);
      expect(scope.levelAt(42), isNull);
      scope.engine.emitPosition(_s(50));
      await set(scope, true);
      expect(scope.source.calls, ['stop', 'follow 1 at 50 s']);
    });
  }

  test('a pause halts the source, keeps the levels, and playing on resumes '
      'it', () async {
    final (scope, _) = await _playing();
    await scope.queueAt(7, PlayerStatus.paused);
    expect(scope.source.calls, ['pause']);
    expect(scope.levelAt(42), 0.5);
    await scope.queueAt(7);
    expect(scope.source.calls, ['pause', 'resume']);
    expect(scope.levelAt(42), 0.5);
  });

  test('the source does not start before the track plays', () async {
    final scope = _Scope();
    await scope.engineAt(_sound(1), 42);
    await scope.queueAt(7, PlayerStatus.paused);
    scope.read();
    await scope.queueAt(7, PlayerStatus.loading);
    expect(scope.source.calls, isEmpty);
    await scope.queueAt(7);
    expect(scope.source.calls, ['follow 1 at 42 s']);
  });

  test('an emptied queue stops the source', () async {
    final (scope, _) = await _playing();
    await scope.queueAt(null, PlayerStatus.idle);
    expect(scope.source.calls, ['stop']);
    expect(scope.levelAt(42), isNull);
  });
}

void _sounds() {
  test('a seek empties the levels and tells the source the place', () async {
    final (scope, _) = await _playing();
    await scope.engineAt(_sound(2), 90);
    expect(scope.source.calls, ['follow 2 at 90 s']);
    expect(scope.levelAt(42), isNull);
    scope.source.send(2, _s(90), 0.7);
    expect(scope.levelAt(90), 0.7);
  });

  test('a seek during a pause is told as paused', () async {
    final (scope, _) = await _playing();
    await scope.queueAt(7, PlayerStatus.paused);
    await scope.engineAt(_sound(2), 90);
    await scope.queueAt(7);
    expect(scope.source.calls, ['pause', 'follow 2 at 90 s, paused', 'resume']);
  });

  test('levels of the track before that come late are not shown', () async {
    final (scope, _) = await _playing();
    final next = _sound(2, itemId: 8);
    await scope.engineAt(next, 0);
    await scope.queueAt(8);
    expect(scope.source.followed.last, next);
    scope.source.send(1, _s(0), 0.9);
    expect(scope.levelAt(0), isNull);
    scope.source.send(2, _s(0), 0.1);
    expect(scope.levelAt(0), 0.1);
  });

  test('levels are unknown while the queue and the engine are at different '
      'items', () async {
    final (scope, _) = await _playing();
    await scope.queueAt(8);
    expect(scope.levelAt(42), isNull, reason: 'the queue moved first');
    scope.source.send(1, _s(42), 0.6);
    expect(scope.levelAt(42), isNull);
    expect(scope.source.calls, isEmpty);
    await scope.engineAt(_sound(2, itemId: 8), 0);
    await scope.engineAt(_sound(3, itemId: 9), 0);
    scope.source.send(3, _s(0), 0.3);
    expect(scope.levelAt(0), isNull, reason: 'the engine moved first');
    await scope.queueAt(9);
    expect(scope.levelAt(0), 0.3);
  });

  test('levels ahead of the sound are shown at their own place', () async {
    final (scope, _) = await _playing();
    scope.source
      ..send(1, _s(46), 0.9)
      ..send(1, _s(44), 0.7);
    expect(scope.levelAt(42), 0.5);
    expect(scope.levelAt(44), 0.7);
    expect(scope.levelAt(46), 0.9);
  });

  test('a source may send levels while it is told what to follow', () async {
    final scope = _Scope();
    scope.source.onFollow = (sound) => scope.source.send(sound.id, _s(42), 0.4);
    await scope.engineAt(_sound(1), 42);
    await scope.queueAt(7);
    scope.read();
    expect(scope.levelAt(42), 0.4);
    await scope.engineAt(_sound(2), 42);
    expect(scope.levelAt(42), 0.4);
  });
}

void _failures() {
  test('without a source the levels stay unknown', () async {
    final scope = _Scope(withSource: false);
    await scope.engineAt(_sound(1), 42);
    await scope.queueAt(7);
    scope.read();
    expect(scope.levels, const LevelBuffer.empty());
  });

  test('a failure makes the levels unknown until the next sound', () async {
    final (scope, _) = await _playing();
    scope.source.fail(1, StateError('no decoder'));
    expect(scope.levelAt(42), isNull);
    scope.source.send(1, _s(43), 0.9);
    expect(scope.levelAt(43), isNull);
    await scope.queueAt(7, PlayerStatus.paused);
    await scope.queueAt(7);
    expect(scope.source.calls, ['stop']);
    await scope.engineAt(_sound(2), 90);
    scope.source.send(2, _s(90), 0.7);
    expect(scope.levelAt(90), 0.7);
  });

  test('a failure of the sound before that comes late leaves the levels of the '
      'one that plays', () async {
    final (scope, _) = await _playing();
    await scope.engineAt(_sound(2), 90);
    scope.source.send(2, _s(90), 0.7);
    scope.source.fail(1, StateError('no decoder'));
    expect(scope.levelAt(90), 0.7);
    expect(scope.source.calls, ['follow 2 at 90 s']);

    scope.source.fail(2, StateError('no decoder'));
    expect(scope.levelAt(90), isNull);
    expect(scope.source.calls, ['follow 2 at 90 s', 'stop']);
  });

  test('a source that throws at every call leaves playback alone', () async {
    final scope = _Scope();
    scope.source.error = StateError('no decoder');
    await scope.engineAt(_sound(1), 42);
    await scope.queueAt(7);
    final reader = scope.read();
    expect(scope.levels, const LevelBuffer.empty());
    await scope.engineAt(_sound(2), 90);
    expect(scope.source.followed, hasLength(2));
    reader.close();
    await scope.container.pump();
    final engine = scope.engine;
    expect(scope.player.calls, isEmpty);
    expect([engine.playCalls, engine.pauseCalls, engine.stopCalls], [0, 0, 0]);
  });
}

/// What the source has to do after any steps in any order.
void _anyOrder() {
  test('after any steps the source runs only while it may, and no levels of '
      'another sound are shown', () async {
    final random = Random(11);
    final scope = _Scope();
    var (drawn, front, soundId, item, engineItem) = (true, true, 1, 1, 1);
    var status = PlayerStatus.paused;
    ProviderSubscription<LevelBuffer>? reader;
    await scope.engineAt(_sound(1, itemId: 1), 0);
    await scope.queueAt(1, status);
    for (var step = 0; step < 300; step++) {
      switch (random.nextInt(7)) {
        case 0:
          await scope.mayDraw(drawn = !drawn);
        case 1:
          await scope.inFront(front = !front);
        case 2:
          status =
              PlayerStatus.values[random.nextInt(PlayerStatus.values.length)];
          await scope.queueAt(item, status);
        case 3:
          await scope.queueAt(item = 1 + random.nextInt(2), status);
        case 4:
          engineItem = 1 + random.nextInt(2);
          await scope.engineAt(_sound(++soundId, itemId: engineItem), 0);
        case 5 when reader == null:
          reader = scope.read();
        default:
          reader?.close();
          reader = null;
          await scope.container.pump();
      }
      final runs =
          reader != null && drawn && front && status == PlayerStatus.playing;
      expect(scope.source.isRunning, runs, reason: 'step $step');
      if (reader == null) continue;
      scope.source
        ..send(soundId - 1, _s(1), 0.9)
        ..send(soundId, _s(2), 0.2);
      expect(scope.levelAt(1), isNull, reason: 'step $step');
      if (runs) {
        final expected = item == engineItem ? 0.2 : null;
        expect(scope.levelAt(2), expected, reason: 'step $step');
      }
    }
  });
}

void main() {
  group('readers', _readers);
  group('when the source runs', _conditions);
  group('the sound that plays', _sounds);
  group('a source that gives nothing', _failures);
  group('any order', _anyOrder);
}
