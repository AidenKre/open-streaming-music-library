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
    final sound = queue.sound();
    await _save(queue, 'a', _titled('Two'), shown: 'Two');
    expect(queue.mediaSession.mediaItem.value?.title, 'Two');
    expect(queue.shown, ('a', _place, true));
    expect(queue.sound(), sound);
  });

  test('a new artist, album, cover and length are shown too', () async {
    final queue = await _playingOne();
    await _save(
      queue,
      'a',
      const TrackmetadataCompanion(
        title: Value('Two'),
        artist: Value('Someone'),
        album: Value('Somewhere'),
        hasAlbumArt: Value(true),
        coverArtId: Value(12),
        duration: Value(75.5),
      ),
      shown: 'Two',
    );
    final track = queue.state.playback.currentTrack!;
    expect(
      (track.artist, track.album, track.hasAlbumArt, track.coverArtId),
      ('Someone', 'Somewhere', true, 12),
    );
    expect(
      queue.state.playback.duration,
      const Duration(seconds: 75, milliseconds: 500),
    );
    final told = queue.mediaSession.mediaItem.value!;
    expect((told.artist, told.album), ('Someone', 'Somewhere'));
  });
}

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
