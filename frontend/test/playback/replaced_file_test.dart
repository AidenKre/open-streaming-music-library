// The server puts another file in place of the one that is streamed.
import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/resting_audio_plugin.dart';
import '../helpers/running_queue.dart';
import '../helpers/server_binding.dart';

const _place = Duration(minutes: 1, seconds: 30);

void main() {
  _syncTests();
  _nothingToLoadTests();
  _meanwhileTests();
  _refusalTests();
  _codecTests();
  _eitherOrderTests();
  _movedOnTests();
  _manyStepsTests();
}

/// The queue a b c d of files of version 1, playing [_place] into [at].
Future<RunningQueue> _playing({
  String at = 'a',
  List<String> downloaded = const [],
}) async {
  const uuids = ['a', 'b', 'c', 'd'];
  final queue = await RunningQueue.create(uuids, downloaded: downloaded);
  await queue.setFileVersions(1);
  for (final uuid in uuids) {
    queue.server.fileVersions[uuid] = 1;
  }
  await queue.start(uuids, at: at);
  await queue.playTo(_place);
  return queue;
}

/// The server refuses the address the current track streams from, or one of
/// the file [version].
Future<void> _refused(RunningQueue queue, {int? version, int source = 1}) =>
    _started(queue, 'source failure', () {
      queue.engine.emitSourceFailure(fileVersion: version, sourceId: source);
    });

/// Runs [act] and waits for what the player makes of it.
Future<void> _started(
  RunningQueue queue,
  String task,
  void Function() act,
) async {
  final started = queue.nextTask(task);
  act();
  await started;
  await queue.settled();
}

void _syncTests() {
  for (final playing in [true, false]) {
    test('a new file of the ${playing ? 'playing' : 'paused'} track is loaded '
        'where the track stood', () async {
      final queue = await _playing(at: 'b');
      if (!playing) await queue.player.pause();
      final loads = queue.engine.seedCalls.length;
      final plays = queue.engine.playCalls;

      await queue.syncBringsFile('b', 2);

      expect(queue.engine.seedCalls, hasLength(loads + 1));
      final load = queue.engine.seedCalls.last;
      expect(load.initialPosition, _place);
      expect(load.cause, PlaybackTransitionCause.reconcileContinuation);
      expect(queue.engine.currentUuid, 'b');
      expect(await queue.loadedVersions(), {'a': 1, 'b': 2, 'c': 1, 'd': 1});
      expect(queue.shown, ('b', _place, playing));
      expect(queue.engine.wantsPlaying, playing);
      expect(queue.engine.playCalls, playing ? greaterThan(plays) : plays);
      await queue.syncBringsFile('b', 2);
      expect(queue.engine.seedCalls, hasLength(loads + 1));
    });
  }

  test('a new file of the next track takes its place, and the playing one is '
      'not touched', () async {
    final queue = await _playing();
    final sound = queue.sound();

    await queue.syncBringsFile('b', 2);

    expect(queue.sound(), sound);
    expect(await queue.loadedVersions(), {'a': 1, 'b': 2, 'c': 1, 'd': 1});
    expect(queue.shown, ('a', _place, true));
  });
}

void _nothingToLoadTests() {
  test('a downloaded track plays on when the server has a new file', () async {
    final queue = await _playing(downloaded: ['a']);
    final sound = queue.sound();

    await queue.syncBringsFile('a', 2);

    expect(queue.sound(), sound);
    expect(queue.engine.refreshedSources, isEmpty);
  });

  test('a sync without a new file loads nothing, one with it does', () async {
    final queue = await _playing();
    final sound = queue.sound();
    await queue.saveMetadata(
      'a',
      const TrackmetadataCompanion(title: Value('New')),
    );
    await queue.syncBringsFile('a', 1);
    expect(queue.sound(), sound);

    await queue.syncBringsFile('a', 2);
    expect(queue.sound(), isNot(sound));
  });

  test('a track that has ended is not loaded by a sync, and by a stopped '
      'player only at the next play', () async {
    final queue = await _playing(at: 'd');
    await queue.playToTheEnd();
    final loads = queue.engine.seedCalls.length;
    await queue.syncBringsFile('d', 2);
    expect(queue.engine.seedCalls, hasLength(loads));
    // Play goes on from what is loaded, so the others are of the new files.
    await queue.syncBringsFile('a', 2);
    expect(queue.engine.seedCalls, hasLength(loads));
    expect((await queue.loadedVersions())['a'], 2);

    await queue.player.stop();
    await queue.syncBringsFile('d', 3);
    expect(queue.engine.seedCalls, hasLength(loads));
    await queue.player.resume();
    await queue.settled();
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect((await queue.loadedVersions())['d'], 3);
  });
}

void _meanwhileTests() {
  test('entries read before a new file arrived are not loaded as they '
      'were', () async {
    // More than the engine is given at once.
    final uuids = [for (var i = 0; i < 100; i++) 't$i'];
    final queue = await RunningQueue.create(uuids);
    await queue.setFileVersions(1);
    await queue.start(uuids, at: 't0');
    final stretch = queue.holdNextStretch();
    final near = (await queue.entries()).firstWhere((e) => e.uuidId == 't40');
    await queue.player.skipToTrack(near.itemId);
    await stretch.read;
    await queue.syncBringsFile('t70', 2);

    stretch.release();
    await queue.loaded('t70');

    expect((await queue.loadedVersions())['t70'], 2);
  });

  test('a track stopped because another server answers keeps its place when a '
      'new file arrives', () async {
    final queue = await _playing();
    await _serverAnswers(queue, 'another');
    await queue.playTo(Duration.zero);
    final loads = queue.engine.seedCalls.length;

    await queue.syncBringsFile('a', 2);
    expect(queue.engine.seedCalls, hasLength(loads));

    await _serverAnswers(queue, testInstanceId);
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(queue.engine.seedCalls.last.initialPosition, _place);
    expect((await queue.loadedVersions())['a'], 2);
  });
}

/// The server with [instanceId] is at the address, and the player has heard.
Future<void> _serverAnswers(RunningQueue queue, String instanceId) async {
  final heard = queue.nextTask('media token');
  await verifyGate(queue.gate, url: 'http://s', instanceId: instanceId);
  await (await heard).settled;
}

void _refusalTests() {
  test('a refused address is asked about once, loaded anew once and starts one '
      'sync', () async {
    final queue = await _playing();
    final loads = queue.engine.seedCalls.length;
    queue.server.fileVersions['a'] = 2;

    await _refused(queue);

    expect(queue.server.asked, ['a']);
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(queue.engine.seedCalls.last.initialPosition, _place);
    expect((await queue.loadedVersions())['a'], 2);
    expect(queue.shown, ('a', _place, true));
    expect(queue.engine.wantsPlaying, isTrue);
    expect(queue.sync.freshSyncs, 1);

    // The new address is refused as well, though the server has no other file.
    await _refused(queue, source: 2);
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(queue.sync.freshSyncs, 1);
  });

  test('a refusal while paused loads the new file and stays paused', () async {
    final queue = await _playing();
    await queue.player.pause();
    queue.server.fileVersions['a'] = 2;

    await _refused(queue);

    expect((await queue.loadedVersions())['a'], 2);
    expect(queue.shown, ('a', _place, false));
    expect(queue.engine.wantsPlaying, isFalse);
  });

  test('the stream in place of a missing download names its file', () async {
    final queue = await _playing(downloaded: ['a']);
    queue.loseFile('a');

    await _refused(queue);

    final stream = queue.engine.refreshedSources.single.entry!;
    expect((stream.filePath, stream.fileVersion), (null, 1));
  });
}

void _codecTests() {
  test('a new file in a codec the device cannot play is streamed '
      'converted', () async {
    final queue = await _playing();
    for (final uuid in ['a', 'b']) {
      await queue.saveMetadata(
        uuid,
        const TrackmetadataCompanion(codec: Value('flac')),
      );
    }
    queue.server.fileVersions['a'] = 2;
    queue.server.codecs['a'] = 'alac';

    await _refused(queue);

    final loaded = queue.engine.seedCalls.last.entries;
    final [a, b] = await _addressesWithoutAlac(loaded.take(2).toList());
    expect(a.queryParameters, {'quality': transcodedFallbackQuality, 'v': '2'});
    expect(b.queryParameters, {'v': '1'});
    expect(queue.shown, ('a', _place, true));
  });
}

/// The addresses of [entries] at the original quality, on a device that plays
/// every codec but ALAC.
Future<List<Uri>> _addressesWithoutAlac(
  List<QueuePlaybackEntry> entries,
) async {
  final plugin = _AddressPlugin();
  final engine = JustAudioEngine(
    plugin,
    streamBaseUrl: 'http://server',
    localSources: LocalSourcePolicy(
      codecs: CodecSupport(
        {...AudioCodecFamily.values}..remove(AudioCodecFamily.alac),
      ),
    ),
  );
  addTearDown(engine.dispose);
  await engine.setSeed(entries, currentItemId: entries.first.itemId);
  await pumpEventQueue();
  return plugin.addresses;
}

class _AddressPlugin extends RestingAudioPlugin {
  List<Uri> addresses = const [];

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) async {
    addresses = [
      for (final source in audioSources) (source as ja.UriAudioSource).uri,
    ];
    return null;
  }
}

void _eitherOrderTests() {
  test('a sync that ends before the refusal is answered leaves one '
      'load', () async {
    final queue = await _playing();
    final loads = queue.engine.seedCalls.length;
    final answer = queue.server.heldAnswer = Completer<void>();
    queue.server.fileVersions['a'] = 2;
    final asked = queue.nextTask('source failure');
    queue.engine.emitSourceFailure();
    final refusal = await asked;
    await queue.syncBringsFile('a', 2, untilSettled: false);
    expect(queue.engine.seedCalls, hasLength(loads + 1));

    answer.complete();
    await refusal.settled;
    await queue.settled();

    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(queue.sync.freshSyncs, 0);
  });

  test('a refusal of the old address after the sync loads nothing', () async {
    final queue = await _playing();
    await queue.syncBringsFile('a', 2);
    final sound = queue.sound();

    await _refused(queue, version: 1);

    expect(queue.sound(), sound);
    expect(queue.sync.freshSyncs, 0);
  });

  test('a sync after the refusal loads nothing more', () async {
    final queue = await _playing();
    queue.server.fileVersions['a'] = 2;
    await _refused(queue);
    final sound = queue.sound();

    await queue.syncBringsFile('a', 2);

    expect(queue.sound(), sound);
  });
}

void _movedOnTests() {
  /// The refusal of a is answered only after [press].
  Future<RunningQueue> answeredAfter(
    Future<void> Function(RunningQueue queue) press,
  ) async {
    final queue = await _playing();
    final answer = queue.server.heldAnswer = Completer<void>();
    queue.server.fileVersions['a'] = 2;
    final asked = queue.nextTask('source failure');
    queue.engine.emitSourceFailure();
    final refusal = await asked;
    await press(queue);
    answer.complete();
    await refusal.settled;
    await queue.settled();
    return queue;
  }

  test('after Next the new file takes the old one\'s place without a '
      'sound', () async {
    late List<Object?> sound;
    final queue = await answeredAfter((queue) async {
      final before = queue.state.queue.currentItemId;
      await queue.player.skipNext();
      expect(queue.engine.currentItemId, isNot(before));
      sound = queue.sound();
    });

    expect(queue.sound(), sound);
    expect(queue.engine.currentUuid, 'b');
    expect((await queue.loadedVersions())['a'], 2);
    expect(queue.sync.freshSyncs, 1);
  });

  test('after Stop nothing is loaded until Play, which goes on from the same '
      'place', () async {
    late int loads;
    final queue = await answeredAfter((queue) async {
      await queue.player.stop();
      loads = queue.engine.seedCalls.length;
    });
    expect(queue.engine.seedCalls, hasLength(loads));

    await queue.player.resume();
    await queue.settled();

    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(queue.engine.seedCalls.last.initialPosition, _place);
    expect((await queue.loadedVersions())['a'], 2);
  });
}

void _manyStepsTests() {
  test('over many new files, refusals and presses each version of the playing '
      'track is loaded once', () async {
    final queue = await _playing();
    final random = Random(11);
    var source = 100;
    for (var step = 0; step < 60; step++) {
      final reason = 'step $step';
      final playing = queue.engine.currentUuid!;
      final uuid = ['a', 'b', 'c', 'd'][random.nextInt(4)];
      final version = queue.server.fileVersions[uuid]! + 1;
      final loads = queue.engine.seedCalls.length;
      final (_, place, wanted) = queue.shown;
      var newLoads = 0;
      switch (random.nextInt(5)) {
        case 0:
          await queue.syncBringsFile(uuid, version);
          newLoads = uuid == playing ? 1 : 0;
        case 1:
          queue.server.fileVersions[playing] =
              queue.server.fileVersions[playing]! + 1;
          await _refused(queue, source: source++);
          newLoads = 1;
        case 2:
          await _refused(queue, source: source++);
        case 3:
          await queue.player.togglePlayPause();
          await queue.settled();
          expect(queue.shown, (playing, place, !wanted), reason: reason);
          continue;
        default:
          await queue.player.skipToTrack(
            (await queue.entries()).firstWhere((e) => e.uuidId == uuid).itemId,
          );
          await queue.settled();
          await queue.playTo(Duration(seconds: step + 1));
          continue;
      }
      expect(
        queue.engine.seedCalls,
        hasLength(loads + newLoads),
        reason: reason,
      );
      expect(queue.shown, (playing, place, wanted), reason: reason);
      expect(
        await queue.loadedVersions(),
        queue.server.fileVersions,
        reason: reason,
      );
    }
  });
}
