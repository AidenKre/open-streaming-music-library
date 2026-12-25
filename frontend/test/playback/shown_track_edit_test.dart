// The playing track is changed on the device while it plays.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/playback/now_playing_publisher.dart';

import '../helpers/run_async_until.dart';
import '../helpers/running_queue.dart';

const _place = Duration(seconds: 30);

void main() {
  _renameTests();
  _downloadTest();
  _otherTrackTests();
}

/// The queue `a b`, playing [_place] into `a`, which has the title 'One'.
Future<RunningQueue> _playingOne() async {
  final queue = await RunningQueue.create(['a', 'b']);
  await queue.saveMetadata('a', _titled('One'));
  queue.container.listen(nowPlayingPublisherProvider, (_, _) {});
  await queue.start(['a', 'b'], at: 'a');
  await queue.playTo(_place);
  expect(queue.mediaSession.mediaItem.value?.title, 'One');
  return queue;
}

TrackmetadataCompanion _titled(String title) =>
    TrackmetadataCompanion(title: Value(title));

/// Saves [change] for the track [uuid] and waits until the player shows the
/// title [shown].
Future<void> _save(
  RunningQueue queue,
  String uuid,
  TrackmetadataCompanion change, {
  required String shown,
}) async {
  await queue.saveMetadata(uuid, change);
  await turnsUntil(
    () => queue.state.playback.currentTrack?.title == shown,
    reason: 'the title $shown',
  );
}

void _renameTests() {
  test('a new title is shown by the player and the media controls, and the '
      'track plays on', () async {
    final queue = await _playingOne();
    const measured = Duration(seconds: 100);
    await queue.shownAfter(
      () => queue.engine.emitDuration(measured),
      (state) => state.playback.duration == measured,
    );
    final sound = queue.sound();
    await _save(queue, 'a', _titled('Two'), shown: 'Two');
    expect(queue.mediaSession.mediaItem.value?.title, 'Two');
    expect(queue.mediaSession.mediaItem.value?.duration, measured);
    expect(queue.shown, ('a', _place, true));
    expect(queue.sound(), sound);
  });

  final edits = <String, (TrackmetadataCompanion, Object?, _Shown)>{
    'artist': (
      const TrackmetadataCompanion(artist: Value('Someone')),
      'Someone',
      (queue) => queue.mediaSession.mediaItem.value?.artist,
    ),
    'album': (
      const TrackmetadataCompanion(album: Value('Somewhere')),
      'Somewhere',
      (queue) => queue.mediaSession.mediaItem.value?.album,
    ),
    'cover': (
      const TrackmetadataCompanion(
        hasAlbumArt: Value(true),
        coverArtId: Value(12),
      ),
      12,
      (queue) => queue.state.playback.currentTrack?.coverArtId,
    ),
    'codec': (
      const TrackmetadataCompanion(codec: Value('wmav2')),
      'wmav2',
      (queue) => queue.state.playback.currentTrack?.codec,
    ),
    'length': (
      const TrackmetadataCompanion(duration: Value(75.5)),
      const Duration(seconds: 75, milliseconds: 500),
      (queue) => queue.mediaSession.mediaItem.value?.duration,
    ),
  };
  for (final MapEntry(key: name, value: (change, expected, shown))
      in edits.entries) {
    test('a new $name alone is shown, and the track plays on', () async {
      final queue = await _playingOne();
      await queue.saveMetadata('a', change);
      await turnsUntil(() => shown(queue) == expected, reason: name);
      expect(queue.shown, ('a', _place, true));
      expect(queue.engine.seedCalls, hasLength(1));
    });
  }
}

void _downloadTest() {
  test('a download of the playing track is shown, and so is one in another '
      'codec, and the track plays on', () async {
    final queue = await _playingOne();
    await queue.download('a');
    await turnsUntil(
      () => queue.state.playback.currentTrack?.isDownloaded ?? false,
      reason: 'the download',
    );
    await queue.download('a', codec: 'opus');
    await turnsUntil(
      () => queue.state.playback.currentTrack?.downloadedCodec == 'opus',
      reason: 'the codec of the download',
    );
    expect(queue.shown, ('a', _place, true));
    expect(queue.engine.seedCalls, hasLength(1));
  });
}

typedef _Shown = Object? Function(RunningQueue queue);

void _otherTrackTests() {
  test('after a skip the next track is followed and the one before is '
      'not', () async {
    final queue = await _playingOne();
    await queue.skipNext();
    await queue.saveMetadata('a', _titled('Old'));
    await _save(queue, 'b', _titled('Three'), shown: 'Three');
    expect(queue.shown, ('b', Duration.zero, true));
    expect(queue.mediaSession.mediaItem.value?.title, 'Three');
    expect(queue.mediaSession.mediaItem.value?.id, 'b');
  });
}
