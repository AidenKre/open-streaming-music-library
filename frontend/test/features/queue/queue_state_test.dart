import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show TrackmetadataCompanion;
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/playback/audio_state.dart' show ShuffleSlice;

import 'queue_harness.dart';

void main() {
  _rowTests();
  _headingTests();
  _headTests();
  _positionTests();
  _waitingTests();
}

void _rowTests() {
  test('a row says what its track is and where it stands', () async {
    final h = await QueueHarness.create(songs: 6);
    await h.writeMetadata(
      QueueHarness.uuidOf(4),
      const TrackmetadataCompanion(
        title: Value(null),
        artist: Value(null),
        duration: Value(null),
        coverArtId: Value(71),
      ),
    );
    await h.play(at: 2, songs: [1, 2, 3, 4], added: [1]);
    final state = await h.showsRead();
    final ids = await h.order();
    QueueRow row(
      int at, {
      required String title,
      String? heading,
      bool isCurrent = false,
      bool isNext = false,
      int? number,
      String? artist = 'Bo',
      int? cover,
      Duration? length = const Duration(minutes: 1),
      bool isAddedByHand = false,
    }) => QueueRow(
      entryId: ids[at],
      heading: heading,
      isCurrent: isCurrent,
      isNext: isNext,
      number: number,
      title: title,
      artist: artist,
      coverArtId: cover,
      length: length,
      isAddedByHand: isAddedByHand,
      canPlay: true,
    );
    expect(state.rows, [
      row(0, title: 'Song 1', artist: 'Ann'),
      row(1, title: 'Song 2', isCurrent: true),
      row(
        2,
        number: 1,
        heading: 'Added by you (1)',
        isNext: true,
        title: 'Song 1',
        artist: 'Ann',
        isAddedByHand: true,
      ),
      row(
        3,
        number: 2,
        heading: 'From your library · in order (2)',
        title: 'Song 3',
      ),
      row(
        4,
        number: 3,
        title: 'Unknown track',
        artist: null,
        cover: 71,
        length: null,
      ),
    ]);
  });

  test('offline a row plays only from this device', () async {
    final h = await QueueHarness.create(songs: 4);
    await h.finishDownload(QueueHarness.uuidOf(3));
    await h.play(at: 1);
    var state = await h.showsRead();
    expect(state.rows.map((row) => row.canPlay), [true, true, true, true]);
    h.goOffline();
    state = await h.shows((state) => !state.rows.last.canPlay);
    expect(state.rows.map((row) => row.canPlay), [false, false, true, false]);
    await h.finishDownload(QueueHarness.uuidOf(4));
    await h.shows((state) => state.rows.last.canPlay);
  });

  test('the next one is the first track to come that plays, offline the first '
      'downloaded one', () async {
    final h = await QueueHarness.create(songs: 7);
    for (final song in [1, 5, 7]) {
      await h.finishDownload(QueueHarness.uuidOf(song));
    }
    await h.play(at: 2);
    var state = await h.showsRead();
    expect(state.nextTitles, ['Song 3']);
    h.goOffline();
    state = await h.shows((state) => !state.row('Song 3').canPlay);
    expect(state.nextTitles, ['Song 5']);
    await h.moveTo(state.row('Song 7').entryId);
    state = await h.shows((state) => state.row('Song 7').isCurrent);
    expect(state.nextTitles, isEmpty);
  });

  test('rows that do not begin at the first track to come have none marked as '
      'next', () async {
    final h = await QueueHarness.create(songs: 300);
    await h.play(at: 10);
    final before = await h.showsRead();
    final moved = before.row('Song 30').entryId;
    h.commands().reportTop(
      moved,
      4,
      lastEntryId: before.row('Song 38').entryId,
    );
    final ids = [...await h.order()]..remove(moved);
    await h.reorder([...ids.take(250), moved, ...ids.skip(250)]);
    final state = await h.shows((state) => state.titles.contains('Song 251'));
    expect(state.rows.first.number, greaterThan(1));
    expect(state.nextTitles, isEmpty);
  });
}

void _headingTests() {
  test(
    'each group has a heading that counts it also beyond the rows',
    () async {
      final h = await QueueHarness.create(songs: 200);
      await h.play(
        at: 1,
        added: [7, 8, 9, 10, 11],
        source: 'artist',
        artistId: 3,
      );
      var state = await h.showsRead();
      expect(state.rows, hasLength(61));
      expect(state.headingTexts, [
        ('Added by you (5)', 'Song 7'),
        ('From Bo · in order (199)', 'Song 2'),
      ]);

      h.player.report(
        h.player.state.copyWith(shuffle: const ShuffleSlice(shuffleOn: true)),
      );
      state = await h.shows(
        (state) => state.headingTexts.last.$1 == 'From Bo · shuffled (199)',
      );
      await h.moveTo((await h.order())[5]);
      state = await h.shows((state) => state.headingTexts.length == 1);
      expect(state.headingTexts, [('From Bo · shuffled (199)', 'Song 2')]);
    },
  );

  test('a single grouping is named after its artist, and a queue whose album '
      'has left the library after that', () async {
    final h = await QueueHarness.create(songs: 3);
    await h.play(
      at: 2,
      songs: [2, 3],
      source: 'album',
      artistId: 4,
      albumId: 9,
    );
    var state = await h.showsRead();
    expect(state.headingTexts.single.$1, 'From Air · in order (1)');
    await h.makeSingles(9);
    state = await h.shows(
      (state) => state.headingTexts.single.$1 != 'From Air · in order (1)',
    );
    expect(state.headingTexts.single.$1, 'From Ann - Singles · in order (1)');
    await h.removeFromLibrary([QueueHarness.uuidOf(1)]);
    await h.shows(
      (state) =>
          state.headingTexts.single.$1 == 'From your library · in order (1)',
    );
  });

  test('tracks added by hand between those of the source have their own '
      'headings', () async {
    final h = await QueueHarness.create(songs: 5);
    await h.play(at: 1, added: [4, 5], songs: [1, 2, 3]);
    final [one, four, five, two, three] = await h.order();
    await h.reorder([one, two, four, five, three]);
    final state = await h.shows((state) => state.headingTexts.length == 3);
    expect(state.headingTexts, [
      ('From your library · in order (2)', 'Song 2'),
      ('Added by you (2)', 'Song 4'),
      ('From your library · in order (2)', 'Song 3'),
    ]);
  });
}

void _headTests() {
  test('the head counts and times the whole queue, and gives no time when one '
      'length is unknown', () async {
    final h = await QueueHarness.create(songs: 200);
    await h.play(at: 1, added: [7]);
    var state = await h.showsRead();
    expect(state.queuedCount, 200);
    expect(state.queuedLength, const Duration(minutes: 200));
    await h.writeMetadata(
      QueueHarness.uuidOf(190),
      const TrackmetadataCompanion(duration: Value(null)),
    );
    state = await h.shows((state) => state.queuedLength == null);
    expect(state.queuedCount, 200);
    expect(state.headingTexts.first.$1, 'Added by you (1)');
  });

  test('the count is unknown before the queue is read and while nothing plays, '
      'and 0 on the last track', () async {
    final h = await QueueHarness.create(songs: 3);
    expect(h.listen().queuedCount, isNull);
    await h.play(at: 3);
    final state = await h.shows((state) => state.queuedLength != null);
    expect(state.queuedCount, 0);
    expect(state.queuedLength, Duration.zero);
    expect(state.headingTexts, isEmpty);
    h.stop();
    await h.shows((state) => state.queuedCount == null);
  });
}

void _positionTests() {
  test('a new position alone gives no new state', () async {
    final h = await QueueHarness.create();
    await h.play(at: 2);
    await h.showsRead();
    final seen = <QueueState>[];
    h.container.listen(
      queueStateProvider(QueuePlacement.tab),
      (_, state) => seen.add(state),
    );
    for (final seconds in [1, 2]) {
      final state = h.player.state;
      h.player.report(
        state.copyWith(
          playback: state.playback.copyWith(
            position: Duration(seconds: seconds),
          ),
        ),
      );
      await h.container.pump();
    }
    expect(seen, isEmpty);
    // The next change is told, and is the only one.
    h.goOffline();
    await h.container.pump();
    expect(seen, hasLength(1));
  });
}

void _waitingTests() {
  test('a stored queue that is not shown is named while offline, and only '
      'then', () async {
    final h = await QueueHarness.create(songs: 6);
    await h.play(at: 6, source: 'artist', artistId: 3);
    final id = (await h.showsRead()).queueId;
    expect(id, h.sessionId);

    // A queue that plays waits for nothing, also with no track to come.
    h.goOffline();
    final last = await h.shows(
      (state) => state.status == const EmptyStatus(),
      placement: QueuePlacement.player,
    );
    await pumpEventQueue(times: 100);
    expect(last.queueId, id);
    expect(h.listen(QueuePlacement.player).waitingFrom, isNull);
    h.goOnline();

    h.stop();
    h.goOffline();
    final waiting = await h.shows((state) => state.waitingFrom != null);
    expect(waiting.waitingFrom?.name, 'Bo');
    expect((waiting.status, waiting.queueId), (const EmptyStatus(), null));

    h.goOnline();
    await h.shows((state) => state.waitingFrom == null);

    h.goOffline();
    await h.shows((state) => state.waitingFrom != null);
    await h.queue.deactivateAll();
    await h.shows((state) => state.waitingFrom == null);

    await h.queue.activateSession(h.sessionId);
    await h.shows((state) => state.waitingFrom != null);
    await h.db.delete(h.db.queueSessionItems).go();
    await h.shows((state) => state.waitingFrom == null);
  });

  test('another queue has another id', () async {
    final h = await QueueHarness.create(songs: 6);
    await h.play(at: 2);
    final first = (await h.showsRead()).queueId;
    await h.play(at: 1, albumId: 8, source: 'album');
    final next = await h.shows((state) => state.queueId != first);
    expect(next.queueId, h.sessionId);
  });
}
