// What must not cut off or move the song that sounds: a new place in the
// queue, a sync, another stream quality, something loaded anew and a move.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/playlist_audio_plugin.dart';
import '../helpers/queue_fixtures.dart';
import '../helpers/running_queue.dart';
import '../helpers/server_binding.dart';

const _place = Duration(minutes: 1, seconds: 30);

/// More tracks than the engine holds: the one at [_far] is not loaded.
final _many = [for (var i = 0; i < 200; i++) 't$i'];
const _far = 150;

void main() {
  _newPlaceTests();
  _offlineSyncTests();
  _qualityTests();
  _failedRebuildTests();
  _endTests();
  _playedAgainTests();
  _endedStopTests();
  _moveTests();
}

/// Records the index of each source that is taken out, and the track and
/// quality of each one that is put in. With [reportsLate] a removal before the
/// playing source is told only by the test, as some platforms do it late.
class _Plugin extends PlaylistAudioPlugin {
  bool reportsLate = false;
  ja.ProcessingState state = ja.ProcessingState.ready;
  @override
  ja.ProcessingState get processingState => state;
  final removed = <int>[];
  final inserted = <(String, String?)>[];

  @override
  Future<void> insertAudioSource(int index, ja.AudioSource source) async {
    final uri = (source as ja.UriAudioSource).uri;
    inserted.add((uri.pathSegments[1], uri.queryParameters['quality']));
    await super.insertAudioSource(index, source);
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    removed.add(index);
    if (!reportsLate) await super.removeAudioSourceAt(index);
  }
}

void _newPlaceTests() {
  group('a new place of the playing song', () {
    test('offline it plays on when its new place is reported late, and a '
        'move onto another stream is still not taken', () async {
      final plugin = _Plugin()..reportsLate = true;
      var offline = false;
      final engine = JustAudioEngine(
        plugin,
        streamBaseUrl: 'http://server:9',
        isOfflineFn: () => offline,
      );
      addTearDown(engine.dispose);
      final unplayable = <int>[];
      engine.unavailableAdvanceStream.listen((a) => unplayable.add(a.itemId));
      await engine.setSeed([
        playbackEntry(1),
        playbackEntry(2),
        playbackEntry(3),
      ], currentItemId: 2);
      await pumpEventQueue();
      offline = true;

      await engine.removeItem(1);
      await pumpEventQueue();
      plugin.moveTo(0);
      await pumpEventQueue();

      expect(unplayable, isEmpty);
      expect(engine.currentItemId, 2);

      plugin.moveTo(1);
      await pumpEventQueue();
      expect(unplayable, [3]);
      expect(engine.currentItemId, 2);
    });
  });
}

void _offlineSyncTests() {
  group('a sync that ends offline', () {
    test('leaves the playing stream, the next one loads the new file, and a '
        'refused stream is loaded anew also offline', () async {
      const uuids = ['c', 'b', 'a'];
      final queue = await RunningQueue.create(uuids);
      await queue.setFileVersions(1);
      await queue.start(uuids, at: 'b');
      await queue.playTo(_place);
      final sound = queue.sound();
      final loads = queue.engine.seedCalls.length;

      queue.goOffline();
      await queue.syncBringsFile('b', 2);
      expect(queue.sound(), sound);
      expect((await queue.loadedVersions())['b'], 1);

      await queue.goOnline();
      await queue.syncBringsFile('b', 2);
      expect(queue.engine.seedCalls, hasLength(loads + 1));
      expect(queue.engine.seedCalls.last.initialPosition, _place);
      expect((await queue.loadedVersions())['b'], 2);

      // The address is refused, and the connection is lost as the server is
      // asked about the file: nothing sounds that could be kept.
      queue.server.asAsked = queue.goOffline;
      queue.server.fileVersions['b'] = 3;
      final refused = queue.nextTask('source failure');
      queue.engine.emitSourceFailure(sourceId: 1);
      await (await refused).settled;
      await queue.settled();
      expect(queue.engine.seedCalls, hasLength(loads + 2));
      expect((await queue.loadedVersions())['b'], 3);
    });
  });
}

/// The queue [uuids] [at] one of them, [_place] into it, over the real engine.
Future<(RunningQueue, _Plugin)> _streamingB({
  List<String> downloaded = const [],
  String at = 'b',
  List<String> uuids = const ['c', 'b', 'a'],
}) async {
  final plugin = _Plugin();
  final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server:9');
  addTearDown(engine.dispose);
  final queue = await RunningQueue.create(
    uuids,
    downloaded: downloaded,
    playedBy: engine,
    api: testApiClient(
      'http://s',
      MockClient((_) async => http.Response('{"quality": "128"}', 200)),
    ),
  );
  await queue.start(uuids, at: at);
  await pumpEventQueue();
  plugin.tick(_place);
  await pumpEventQueue();
  return (queue, plugin);
}

/// Runs [change] and waits until the engine has built what it makes anew.
Future<void> _rebuilt(
  RunningQueue queue,
  Future<void> Function(SettingsNotifier settings) change,
) async {
  final started = queue.nextTask('quality rebuild');
  await change(queue.container.read(settingsProvider.notifier));
  await queue.container.pump();
  await (await started).settled;
  await pumpEventQueue();
}

void _qualityTests() {
  group('another stream quality', () {
    test('as the default it does not touch the downloaded song that plays, '
        'and builds the streams around it anew', () async {
      final (queue, plugin) = await _streamingB(downloaded: ['b']);
      final seeks = [...plugin.places];

      await _rebuilt(queue, (settings) => settings.setStreamQualityFull('128'));

      expect(plugin.inserted, [('c', '128'), ('a', '128')]);
      expect(plugin.removed, [0, 2]);
      expect(plugin.places, seeks);
    });

    test('for this session, offline, it leaves the playing stream to its '
        'buffer and builds the others anew', () async {
      final (queue, plugin) = await _streamingB();
      final seeks = [...plugin.places];
      queue.goOffline();

      await _rebuilt(
        queue,
        (settings) async => settings.setStreamQualityTemporary('320'),
      );

      expect(plugin.inserted, [('c', '320'), ('a', '320')]);
      expect(plugin.places, seeks);
    });

    test('for this session it changes the playing stream and those loaded '
        'ahead at once', () async {
      final (queue, plugin) = await _streamingB();

      await _rebuilt(
        queue,
        (settings) async => settings.setStreamQualityTemporary('320'),
      );

      expect(plugin.inserted, [('c', '320'), ('b', '320'), ('a', '320')]);
      expect(plugin.places.last, _place.inSeconds);
      expect(plugin.currentIndex, 1);
    });

    for (final (name, asAndroid) in [('Android', true), ('iOS', false)]) {
      test('on $name the playing stream, last of those loaded, keeps its '
          'place', () async {
        final (queue, plugin) = await _streamingB(at: 'a');
        plugin.removesAsAndroid = asAndroid;

        await _rebuilt(
          queue,
          (settings) async => settings.setStreamQualityTemporary('320'),
        );

        expect(plugin.currentIndex, 2);
        expect(plugin.position, _place);
      });
    }

    test('on Android the place is still followed when the new stream of the '
        'last one loaded fails later', () async {
      const later = Duration(minutes: 3, seconds: 20);
      // Four: the index Android then reports is not the one before the last.
      final (queue, plugin) = await _streamingB(
        uuids: ['d', 'c', 'b', 'a'],
        at: 'a',
      );
      plugin.removesAsAndroid = true;
      await _rebuilt(
        queue,
        (settings) async => settings.setStreamQualityTemporary('320'),
      );

      plugin.tick(later);
      await pumpEventQueue();
      plugin.state = ja.ProcessingState.idle;
      plugin.tick(Duration.zero);
      await pumpEventQueue();

      expect(queue.shown.$2, later);
    });
  });
}

void _failedRebuildTests() {
  group('a new stream that fails while the seek back to it waits', () {
    test('is told as the failure of that stream', () async {
      final plugin = _Plugin();
      final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server:9');
      addTearDown(engine.dispose);
      final failed = <int?>[];
      engine.sourceFailures
          .where((failure) => !failure.uncertain)
          .listen((failure) => failed.add(failure.source?.itemId));
      await engine.setSeed([
        playbackEntry(1),
        playbackEntry(2),
        playbackEntry(3),
      ], currentItemId: 2);
      await pumpEventQueue();
      // The audio player never ends this seek.
      plugin.holdsMoves = true;
      await engine.rebuildStreams();
      await pumpEventQueue();

      plugin.state = ja.ProcessingState.idle;
      plugin.fail('unreachable');
      await pumpEventQueue();

      expect(failed, [2]);
    });
  });
}

void _endTests() {
  group('the ended track, loaded anew', () {
    test('plays from its start at Play and is saved so; played again and '
        'paused, Play goes on where it was', () async {
      const nearTheEnd = Duration(minutes: 3);
      final queue = await RunningQueue.create(['b', 'a', 'x']);
      await queue.start(['b', 'a'], at: 'a');
      await queue.playTo(nearTheEnd);
      await queue.playToTheEnd();

      // As after a download or another quality: ready there again, at rest.
      queue.engine.emitPlayerState(
        const EngineTransportState(false, EngineProcessingState.ready),
      );
      await pumpEventQueue();
      await queue.player.pause();
      expect(await queue.storedPlace(), ('a', 0));
      await queue.player.togglePlayPause();
      expect(queue.engine.playedFrom.last, Duration.zero);
      expect(queue.shown, ('a', Duration.zero, true));

      await queue.playTo(nearTheEnd);
      await queue.playToTheEnd();
      await queue.player.skipToTrack((await queue.itemIds()).last);
      await queue.playTo(_place);
      await queue.player.pause();
      await queue.player.resume();
      expect(queue.engine.playedFrom.last, _place);

      // A Stop ends the matter: a track added after it loads and plays nothing.
      await queue.playTo(nearTheEnd);
      await queue.playToTheEnd();
      await queue.player.stop();
      final loads = queue.engine.seedCalls.length;
      await queue.addToQueue(['x']);
      expect(queue.shown, ('a', Duration.zero, false));
      expect(queue.engine.seedCalls, hasLength(loads));

      // Left for another track and come back to, at rest: it has not ended.
      final ids = await queue.itemIds();
      await queue.player.resume();
      await queue.player.skipToTrack(ids.last);
      await queue.playTo(nearTheEnd);
      await queue.playToTheEnd();
      for (final id in [ids[1], ids.last]) {
        await queue.player.skipToTrack(id);
        await queue.player.pause();
      }
      queue.engine.emitPlayerState(
        const EngineTransportState(false, EngineProcessingState.ready),
      );
      await pumpEventQueue();
      await queue.addToQueue(['b']);
      expect(queue.shown.$1, 'x');
    });
  });
}

void _playedAgainTests() {
  group('the ended track, played again and not yet heard', () {
    test('stays the current one when a track is added', () async {
      final queue = await RunningQueue.create(['b', 'a', 'x']);
      await queue.start(['b', 'a'], at: 'a');
      await queue.playTo(const Duration(minutes: 3));
      await queue.playToTheEnd();

      await queue.player.skipToTrack((await queue.itemIds()).last);
      queue.engine.emitPlayerState(
        const EngineTransportState(true, EngineProcessingState.buffering),
      );
      await pumpEventQueue();
      await queue.addToQueue(['x']);

      expect(queue.shown.$1, 'a');
      expect(await queue.uuids(), ['b', 'a', 'x']);
    });
  });
}

void _endedStopTests() {
  group('a Stop of the ended queue', () {
    test('after another server answered at the address saves the start of the '
        'track', () async {
      final queue = await RunningQueue.create(['b', 'a']);
      await verifyGate(queue.gate, url: 'http://s', instanceId: 'own');
      await queue.start(['b', 'a'], at: 'a');
      await queue.playTo(const Duration(minutes: 3));
      await queue.playToTheEnd();

      final heard = queue.nextTask('media token');
      await verifyGate(queue.gate, url: 'http://s', instanceId: 'another');
      await (await heard).settled;
      await queue.player.stop();

      expect(await queue.storedPlace(), ('a', 0));
    });
  });
}

void _moveTests() {
  group('a move onto an entry that is not loaded', () {
    test('by a tap loads it there and seeks nowhere; onto a loaded one it '
        'seeks once', () async {
      final queue = await RunningQueue.create(_many);
      await queue.start(_many, at: 't0');
      final ids = await queue.itemIds();
      final loads = queue.engine.seedCalls.length;
      expect(queue.engine.hasItem(ids[_far]), isFalse);

      await queue.player.skipToTrack(ids[_far]);
      await queue.settled();
      expect(queue.engine.seedCalls, hasLength(loads + 1));
      expect(queue.engine.seekedItems, isEmpty);
      expect(queue.engine.currentUuid, 't150');
      expect(queue.engine.wantsPlaying, isTrue);

      await queue.player.skipToTrack(ids[_far + 1]);
      await queue.settled();
      expect(queue.engine.seekedItems, [ids[_far + 1]]);
    });

    test('offline past an unplayable song loads it there and seeks '
        'nowhere', () async {
      final queue = await RunningQueue.create(_many, downloaded: ['t150']);
      await queue.start(_many, at: 't0');
      final ids = await queue.itemIds();
      final loads = queue.engine.seedCalls.length;
      queue.goOffline();

      await queue.moved(() async {
        queue.engine.emitUnavailableAdvance(
          UnavailableAdvance(itemId: ids[0], playPosition: 0),
        );
      });

      expect(queue.engine.seedCalls, hasLength(loads + 1));
      expect(queue.engine.currentUuid, 't150');
      expect(queue.engine.seekedItems, isEmpty);
    });
  });
}
