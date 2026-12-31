// The stream of the playing song breaks after its download has landed.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';

import '../helpers/fake_playback_engine.dart';
import '../helpers/running_queue.dart';

const _place = Duration(minutes: 1, seconds: 30);

void main() {
  _goesOnTests();
  _laterOfflineTests();
  _brokenFileTests();
}

void _goesOnTests() {
  final breaks = <String, void Function(RunningQueue)>{
    'and the server does not answer': (_) {},
    'and the app is offline': (queue) => queue.goOffline(),
    'and the server still has the song': (queue) =>
        queue.server.fileVersions['b'] = 1,
  };
  for (final MapEntry(key: name, value: prepare) in breaks.entries) {
    test('a stream breaks $name: the song goes on from its file at the same '
        'place', () async {
      final queue = await _playing();
      final loads = queue.engine.seedCalls.length;
      await queue.downloadLands('b');
      expect(queue.engine.seedCalls, hasLength(loads));
      prepare(queue);

      await _breaks(queue, source: 1);

      expect(queue.engine.seedCalls, hasLength(loads + 1));
      _expectFromFile(queue.engine.seedCalls.last);
      expect(queue.engine.currentUuid, 'b');
      expect(queue.shown, ('b', _place, true));
      expect(queue.engine.wantsPlaying, isTrue);
    });
  }

  test('a paused stream that breaks stays paused on its file', () async {
    final queue = await _playing();
    await queue.downloadLands('b');
    await queue.player.pause();
    final plays = queue.engine.playCalls;

    await _breaks(queue, source: 1);

    _expectFromFile(queue.engine.seedCalls.last);
    expect(queue.engine.playCalls, plays);
    expect(queue.shown, ('b', _place, false));
  });
}

void _laterOfflineTests() {
  test('a broken stream whose download lands before the app goes offline is '
      'not skipped', () async {
    final queue = await _playing();
    await _breaks(queue, source: 1);
    await queue.download('b');

    queue.goOffline();
    await queue.container.pump();
    await queue.settled();

    _expectFromFile(queue.engine.seedCalls.last);
    expect(queue.shown, ('b', _place, true));
  });
}

void _brokenFileTests() {
  test('a file that does not play is not tried again when the stream in its '
      'place breaks', () async {
    final queue = await _playing();
    final issues = queue.collectIssues();
    await queue.downloadLands('b');
    await _breaks(queue, source: 1);
    _expectFromFile(queue.engine.seedCalls.last);
    final loads = queue.engine.seedCalls.length;

    await _breaks(queue, source: 2); // the file
    await _breaks(queue, source: 3); // the stream in its place

    expect(
      [
        for (final issue in issues.whereType<PlaybackSourceFailed>())
          issue.kind,
      ],
      [
        SourceFailureKind.transient,
        SourceFailureKind.damagedLocalFile,
        SourceFailureKind.transient,
      ],
    );
    expect(queue.engine.seedCalls, hasLength(loads));
    expect(queue.shown, ('b', _place, true));

    queue.goOffline();
    await queue.container.pump();
    await queue.settled();

    expect(queue.engine.currentUuid, 'd');
  });
}

void _expectFromFile(SeedCall load) {
  expect(load.currentSourceKind, PlaybackSourceKind.local);
  expect(load.initialPosition, _place);
  expect(load.cause, PlaybackTransitionCause.reconcileContinuation);
}

/// The queue c b a d, all streamed but d, playing [_place] into b.
Future<RunningQueue> _playing() async {
  const uuids = ['c', 'b', 'a', 'd'];
  final queue = await RunningQueue.create(uuids, downloaded: ['d']);
  await queue.setFileVersions(1);
  await queue.start(uuids, at: 'b');
  await queue.playTo(_place);
  return queue;
}

/// The current source, the one with the id [source], breaks.
Future<void> _breaks(RunningQueue queue, {required int source}) async {
  final heard = queue.nextTask('source failure');
  queue.engine.emitSourceFailure(sourceId: source);
  await heard;
  await queue.settled();
}
