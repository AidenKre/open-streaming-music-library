// What happens to the source that plays when a download or another quality
// comes for its song.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/playlist_audio_plugin.dart';
import '../helpers/server_binding.dart' show SettablePermit;

const _place = Duration(seconds: 42);

/// The items of the queue in play order; the second one plays.
const _before = 9, _playing = 5, _behind = 2;

void main() {
  group('a download that lands', _landingTests);
  group('a download that lands for a stream that does not play', _brokenTests);
  group('the playing source changes', _swapTests);
  group('changes in every order', _everyOrderTests);
}

void _landingTests() {
  test('leaves the playing stream alone, and the songs behind it take their '
      'files', () async {
    final (:engine, :plugin) = await _loaded();

    await _refresh(engine, onDevice: {_playing, _behind});

    expect(plugin.calls, ['remove 2', 'insert 2']);
    expect(plugin.playingAddress.path, '/tracks/u5/stream');
    expect(plugin.addresses.last.toFilePath(), '/dl/2');
    expect(engine.sourceKindOf(_playing), PlaybackSourceKind.remote);
  });

  test('and is deleted again changes nothing for the playing stream, offline '
      'neither', () async {
    for (final offline in [false, true]) {
      final (:engine, :plugin) = await _loaded(offline: offline);
      final unavailable = <UnavailableAdvance>[];
      final sub = engine.unavailableAdvanceStream.listen(unavailable.add);
      addTearDown(sub.cancel);

      await _refresh(engine, onDevice: {_playing});
      await _refresh(engine, onDevice: {});

      expect(plugin.calls, isEmpty);
      expect(unavailable, isEmpty);
    }
  });

  test('is what the song goes over to with another quality', () async {
    final (:engine, :plugin) = await _loaded();
    await _refresh(engine, onDevice: {_playing});
    expect(plugin.calls, isEmpty);

    await engine.rebuildCurrentSource();
    await engine.whenApplied();

    expect(plugin.playingAddress.toFilePath(), '/dl/5');
  });
}

void _brokenTests() {
  for (final plays in [true, false]) {
    test('gives a broken stream its file at the same place, '
        '${plays ? 'and it plays on' : 'and it stays paused'}', () async {
      final (:engine, :plugin) = await _loaded();
      if (plays) await engine.play();
      await engine.whenApplied();
      plugin.calls.clear();
      plugin.fail();

      await _refresh(engine, onDevice: {_playing});

      expect(plugin.calls, [
        'stop',
        'insert 2',
        'seek 42 s in 2',
        'remove 1',
        if (plays) 'play',
      ]);
      expect(plugin.playingAddress.toFilePath(), '/dl/5');
    });
  }

  test('gives a stream without its token its file', () async {
    final (:engine, :plugin) = await _loaded(mayUseToken: false);

    await _refresh(engine, onDevice: {_playing});

    expect(plugin.calls, ['insert 2', 'seek 42 s in 2', 'remove 1']);
    expect(plugin.playingAddress.toFilePath(), '/dl/5');
  });
}

/// The two ways to another quality.
final _qualityChanges = <String, Future<void> Function(JustAudioEngine)>{
  'of the playing song': (engine) =>
      (engine..setStreamQuality('320')).rebuildCurrentSource(),
  'of every song': (engine) =>
      (engine..setStreamQuality('320')).rebuildAllSources(),
};

void _swapTests() {
  for (final MapEntry(key: name, value: change) in _qualityChanges.entries) {
    test('to another quality $name: the new source comes in, playback goes '
        'there, the old one goes', () async {
      final (:engine, :plugin) = await _loaded();

      await change(engine);
      await engine.whenApplied();

      expect(plugin.calls.take(3), ['insert 2', 'seek 42 s in 2', 'remove 1']);
      expect(plugin.heard, [_playing, _playing]);
      expect(plugin.playingAddress.queryParameters['quality'], '320');
      expect(plugin.items, [_before, _playing, _behind]);
    });

    test('to another quality $name, the only one in the queue: it never runs '
        'out', () async {
      final (:engine, :plugin) = await _loaded(items: [_playing]);

      await change(engine);
      await engine.whenApplied();

      expect(plugin.hasRunOut, isFalse);
      expect(plugin.items, [_playing]);
      expect(plugin.playingAddress.queryParameters['quality'], '320');
      expect(plugin.position, _place);
    });

    test('to another quality $name after its stream broke: it plays on once '
        'everything is in place', () async {
      final (:engine, :plugin) = await _loaded();
      await engine.play();
      await engine.whenApplied();
      plugin.calls.clear();
      plugin.fail();

      await change(engine);
      await engine.whenApplied();
      await pumpEventQueue();

      expect(plugin.calls.first, 'stop');
      expect(plugin.calls.last, 'play');
      expect(plugin.items, [_before, _playing, _behind]);
    });
  }

  test('to the stream when its download is deleted online', () async {
    final (:engine, :plugin) = await _loaded(onDevice: {_playing});

    await _refresh(engine, onDevice: {});

    expect(plugin.calls, ['insert 2', 'seek 42 s in 2', 'remove 1']);
    expect(plugin.playingAddress.path, '/tracks/u5/stream');
  });

  for (final (call, before) in [
    ('insert 2', <String>[]),
    ('seek 42 s in 2', ['insert 2']),
  ]) {
    test('while another queue is loaded during "$call": nothing more is done '
        'to the new queue', () async {
      final (:engine, :plugin) = await _loaded();
      final held = plugin.held[call] = Completer<void>();
      await engine.rebuildCurrentSource();
      await pumpEventQueue();

      await engine.setSeed([
        for (final (at, id) in [7, 8, 6].indexed) _entry(id, at),
      ], currentItemId: 7);
      held.complete();
      await engine.whenApplied();
      await pumpEventQueue();

      expect(plugin.calls, [...before, call, 'load']);
    });
  }
}

final _steps = <String, Future<void> Function(JustAudioEngine)>{
  'landed': (engine) => _refresh(engine, onDevice: {_playing, _behind}),
  'deleted': (engine) => _refresh(engine, onDevice: {}),
  for (final MapEntry(:key, :value) in _qualityChanges.entries)
    'quality $key': value,
  'behind removed': (engine) => engine.removeItem(_behind),
  'behind added': (engine) => engine.addEntries([_entry(_behind, 2)]),
};

void _everyOrderTests() {
  for (final first in _steps.keys) {
    test('from "$first" on: only the playing song is heard, at its '
        'place', () async {
      for (final second in _steps.keys) {
        for (final third in _steps.keys) {
          await _expectUndisturbed([first, second, third]);
        }
      }
    });
  }
}

/// Takes the [steps] of [_steps] while the song plays.
Future<void> _expectUndisturbed(List<String> steps) async {
  final (:engine, :plugin) = await _loaded();
  final moves = <int?>[];
  final failures = <EngineCommandFailure>[];
  final seen = <PlaybackObservation>[];
  final subs = [
    engine.currentItemIdStream.listen(moves.add),
    engine.commandFailures.listen(failures.add),
    engine.observations.listen(seen.add),
  ];
  for (final step in steps) {
    await _steps[step]!(engine);
  }
  await engine.whenApplied();
  await pumpEventQueue();

  expect(plugin.heard.toSet(), {_playing}, reason: '$steps');
  expect(plugin.position, _place, reason: '$steps');
  expect(plugin.items, engine.loadedItemIds, reason: '$steps');
  expect(moves, isEmpty, reason: '$steps');
  expect(failures, isEmpty, reason: '$steps');
  expect(
    seen.where((o) => o.source?.itemId != _playing),
    isEmpty,
    reason: '$steps',
  );
  expect(seen.lastOrNull?.uncertain, isNot(true), reason: '$steps');
  for (final sub in subs) {
    await sub.cancel();
  }
}

QueuePlaybackEntry _entry(int id, int at, {bool onDevice = false}) =>
    QueuePlaybackEntry(
      itemId: id,
      queueType: QueueItemTypes.main,
      canonicalPosition: at,
      playPosition: at,
      uuidId: 'u$id',
      filePath: onDevice ? '/dl/$id' : null,
    );

const _queue = [_before, _playing, _behind];

/// Tells [engine] that the songs [onDevice], and no others, are downloaded.
Future<void> _refresh(
  JustAudioEngine engine, {
  required Set<int> onDevice,
}) async {
  await engine.refreshLoadedSourcesForAvailabilityChanges([
    for (final (at, id) in _queue.indexed)
      _entry(id, at, onDevice: onDevice.contains(id)),
  ]);
  await engine.whenApplied();
  await pumpEventQueue();
}

/// An engine that is 42 seconds into the item [_playing] of the queue [items].
Future<({JustAudioEngine engine, PlaylistAudioPlugin plugin})> _loaded({
  List<int> items = _queue,
  Set<int> onDevice = const {},
  bool offline = false,
  bool mayUseToken = true,
}) async {
  final plugin = PlaylistAudioPlugin();
  final engine = JustAudioEngine(
    plugin,
    isOfflineFn: () => offline,
    streamBaseUrl: 'http://server:1',
    streamMediaToken: 't',
    mediaTokenPermit: SettablePermit(allow: mayUseToken),
    log: (_) {},
  );
  addTearDown(engine.dispose);
  await engine.setSeed(
    [
      for (final (at, id) in items.indexed)
        _entry(id, at, onDevice: onDevice.contains(id)),
    ],
    currentItemId: _playing,
    initialPosition: _place,
  );
  await engine.whenApplied();
  plugin.calls.clear();
  return (engine: engine, plugin: plugin);
}
