// What the engine tells of a load: only that it failed.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/resting_audio_plugin.dart';
import '../helpers/server_binding.dart' show FixedPermit;

void main() {
  _failedLoadTests();
  _otherEndTests();
}

const _token = 'media-token-A';

/// A plugin whose loads the test ends, in the order they were made.
class _LoadingPlugin extends RestingAudioPlugin {
  final loads = <Completer<Duration?>>[];

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) {
    loads.add(Completer());
    return loads.last.future;
  }
}

class _Loading {
  _Loading() {
    addTearDown(engine.dispose);
    engine.loadFailures.listen(failures.add);
  }

  final plugin = _LoadingPlugin();
  final log = <String>[];
  final failures = <EngineLoadFailure>[];
  late final engine = JustAudioEngine(
    plugin,
    streamBaseUrl: 'http://server',
    streamMediaToken: _token,
    mediaTokenPermit: const FixedPermit(),
    log: log.add,
  );

  /// Loads the tracks song10 and song11, to begin with song[itemId].
  Future<void> load(int itemId) async {
    await engine.setSeed(
      [
        for (final id in const [10, 11])
          QueuePlaybackEntry(
            itemId: id,
            queueType: QueueItemTypes.main,
            canonicalPosition: id,
            playPosition: id,
            uuidId: 'song$id',
          ),
      ],
      currentItemId: itemId,
      sessionId: 4,
    );
    await pumpEventQueue();
  }

  Future<void> fail(int load, Object error) {
    plugin.loads[load].completeError(error);
    return pumpEventQueue();
  }
}

void _failedLoadTests() {
  test('a load that fails is reported once, with its track and error code, and '
      'logged without the access token', () async {
    final loading = _Loading();
    await loading.load(11);
    expect(loading.failures, isEmpty);
    await loading.fail(
      0,
      ja.PlayerException(
        404,
        '$_token refused: '
        'http://server/tracks/song11/stream?access_token=$_token',
        1,
      ),
    );

    final failure = loading.failures.single;
    expect(failure.source.trackUuid, 'song11');
    expect(failure.source.itemId, 11);
    expect(failure.source.sessionId, 4);
    expect(failure.errorCode, 404);
    expect(failure.seedRevision, loading.engine.playlistRevision);
    expect(loading.log.single, contains('/tracks/song11/stream'));
    expect(loading.log.single, isNot(contains(_token)));
  });

  test('a load that fails with an error that is not the player\'s is reported '
      'without a code, and logged without the access token', () async {
    final loading = _Loading();
    await loading.load(10);
    await loading.fail(0, StateError('no route with $_token'));

    final failure = loading.failures.single;
    expect((failure.source.trackUuid, failure.errorCode), ('song10', null));
    expect(loading.log.single, contains('no route with'));
    expect(loading.log.single, isNot(contains(_token)));
  });
}

void _otherEndTests() {
  test('a load that succeeds is not reported', () async {
    final loading = _Loading();
    await loading.load(10);
    loading.plugin.loads.single.complete(const Duration(minutes: 3));
    await pumpEventQueue();
    expect(loading.failures, isEmpty);
  });

  test('a load that a newer one replaced is not reported, however it ends; the '
      'newer one is', () async {
    final loading = _Loading();
    for (var i = 0; i < 4; i++) {
      await loading.load(10);
    }
    await loading.load(11);
    await loading.fail(0, ja.PlayerException(1, 'gone', 0));
    await loading.fail(1, StateError('gone'));
    await loading.fail(2, ja.PlayerInterruptedException('replaced'));
    loading.plugin.loads[3].complete(null);
    await pumpEventQueue();
    expect(loading.failures, isEmpty);

    await loading.fail(4, ja.PlayerException(7, 'gone', 0));
    expect(loading.failures.single.source.trackUuid, 'song11');
    expect(loading.failures.single.errorCode, 7);
  });

  test('a load that a Stop ends is not reported', () async {
    final loading = _Loading();
    await loading.load(10);
    await loading.engine.stop();
    await loading.fail(0, ja.PlayerInterruptedException('stopped'));
    expect(loading.failures, isEmpty);
  });
}
