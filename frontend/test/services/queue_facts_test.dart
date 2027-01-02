import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/queue_facts.dart';

import '../helpers/running_queue.dart';
import '../helpers/shown_states.dart';

void main() {
  _nextTrackTests();
  _originTests();
}

void _nextTrackTests() {
  test('the next track is the one that Next then plays, after a skip, a '
      'shuffle, Play next and each repeat mode', () async {
    final queue = await RunningQueue.create([...'abcdex'.split('')]);
    await queue.start(['a', 'b', 'c', 'd', 'e'], at: 'a');
    Future<void> expectNext(String uuid) async {
      await queue.container.shows(nextTrackProvider, (t) => t?.uuidId == uuid);
    }

    await expectNext('b');
    await queue.skipNext();
    await expectNext('c');
    // The lowest draws make d e c of c d e.
    await queue.player.toggleShuffle();
    await expectNext('d');
    await queue.playNext(['x']);
    await expectNext('x');
    await queue.skipNext();
    expect(queue.shown.$1, 'x');
    await expectNext('d');
    for (final uuid in ['d', 'e', 'c']) {
      await queue.skipNext();
      expect(queue.shown.$1, uuid);
    }
    await queue.container.shows(nextTrackProvider, (track) => track == null);

    await queue.player.cycleQueueRepeatMode();
    await expectNext('a');
    await queue.player.cycleQueueRepeatMode();
    await expectNext('c');
    await queue.player.skipNext();
    expect(queue.shown.$1, 'c');
  });

  test('offline the next track is the next one on the device', () async {
    final queue = await RunningQueue.create(
      ['a', 'b', 'c', 'd'],
      downloaded: ['a', 'd'],
    );
    await queue.start(['a', 'b', 'c', 'd'], at: 'a');
    await queue.container.shows(nextTrackProvider, (t) => t?.uuidId == 'b');
    queue.goOffline();
    await queue.container.shows(nextTrackProvider, (t) => t?.uuidId == 'd');
    await queue.skipNext();
    expect(queue.shown.$1, 'd');
  });
}

void _originTests() {
  test('the origin is that of the queue that plays, and unknown once none '
      'does', () async {
    final queue = await RunningQueue.create(['a', 'b']);
    final ofAlbum = PlayList(
      const ['b'],
      0,
      CollectionSource.of(TrackScope(await queue.fixture.track('b')).album!),
    );
    expect(queue.container.read(queueOriginProvider), isNull);
    await queue.start(['a', 'b'], at: 'a');
    await queue.container.shows(queueOriginProvider, (o) => o is LibraryOrigin);
    await queue.submit(ofAlbum);
    await queue.container.shows(
      queueOriginProvider,
      (o) => o?.name == 'Singles 2',
    );
    await queue.syncedDeletionOf(['a', 'b']);
    await queue.container.shows(
      queueOriginProvider,
      (origin) => origin == null,
    );
  });
}
