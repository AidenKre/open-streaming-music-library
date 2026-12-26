import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/table_watch.dart';

import '../helpers/query_probes.dart';
import '../helpers/queue_fixtures.dart';
import '../helpers/server_binding.dart';
import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

void main() {
  _addedByHandTests();
  _toComeTests();
  _originTests();
  _nextTests();
}

/// The tracks e d c b a, of 10, 20, 40, 80 and 160 seconds, by Ann (4): e and d
/// on her album Air (9), c a single of hers (7), and b and a on Bo's (3) Cove
/// (8).
class _Store {
  _Store._(this._quietTime);

  static Future<_Store> create({Duration quietTime = Duration.zero}) async {
    final store = _Store._(quietTime);
    await seedTestBinding(store.db);
    final seed = CatalogSeed(store.db);
    await seed.artist(4, 'Ann');
    await seed.artist(3, 'Bo');
    await seed.album(9, artistId: 4, name: 'Air');
    await seed.album(7, artistId: 4, single: true);
    await seed.album(8, artistId: 3, name: 'Cove');
    for (final (uuid, artist, album, seconds) in const [
      ('e', 4, 9, 10.0),
      ('d', 4, 9, 20.0),
      ('c', 4, 7, 40.0),
      ('b', 3, 8, 80.0),
      ('a', 3, 8, 160.0),
    ]) {
      await seed.track(
        uuid,
        artistId: artist,
        albumId: album,
        duration: seconds,
        downloaded: uuid == 'c' || uuid == 'd',
      );
    }
    return store;
  }

  final Duration _quietTime;
  final selects = SelectRecorder(capture: true);
  late final db = testDatabase(interceptor: selects);
  late final queue = QueueRepository(db);
  late final facts = QueueFactsRepository(db, queue, quietTime: _quietTime);

  Future<int> start({
    String source = 'library',
    int? artistId,
    int? albumId,
    List<String> uuids = const ['e', 'd', 'c', 'b', 'a'],
  }) => queue.createSessionFromExplicitList(
    sourceType: source,
    sourceArtistId: artistId,
    sourceAlbumId: albumId,
    trackUuids: uuids,
  );

  Future<List<int>> entriesOf(int sessionId) =>
      queue.itemIdsInPlayOrder(sessionId);

  Future<String?> next(
    int sessionId,
    int itemId,
    QueueRepeatMode repeat, {
    Set<String>? onDevice,
  }) async {
    final track = await facts
        .watchNextTrack(
          sessionId,
          itemId,
          repeat: repeat,
          playsOffline: onDevice == null
              ? null
              : (track) => onDevice.contains(track.uuidId),
        )
        .first;
    return track?.uuidId;
  }

  Future<void> setLength(String uuid, double? seconds) =>
      (db.update(db.trackmetadata)..where((t) => t.uuidId.equals(uuid))).write(
        TrackmetadataCompanion(duration: Value(seconds)),
      );
}

/// The values of [stream], one by one.
Future<T> Function() _valuesOf<T>(Stream<T> stream) {
  final values = StreamIterator(stream);
  addTearDown(values.cancel);
  return () async {
    expect(await values.moveNext(), isTrue);
    return values.current;
  };
}

void _addedByHandTests() {
  test('an entry is known as one that was added by hand or as one of the '
      'source, until it leaves the queue', () async {
    final store = await _Store.create();
    final sessionId = await store.start();
    final [first, ...] = await store.entriesOf(sessionId);
    final [added] = await store.queue.appendManualItems(sessionId, ['e']);
    Stream<bool?> watch(int id) => store.facts.watchAddedByHand(sessionId, id);
    expect(await watch(first).first, isFalse);
    final next = _valuesOf(watch(added));
    expect(await next(), isTrue);

    await store.queue.removeItem(sessionId, added);
    expect(await next(), isNull);
  });
}

void _toComeTests() {
  test('the tracks after an entry are counted and timed by group, again after '
      'each change', () async {
    final store = await _Store.create();
    final sessionId = await store.start();
    final second = (await store.entriesOf(sessionId))[1];
    final next = _valuesOf(store.facts.watchTracksToCome(sessionId, second));
    expect(await next(), (added: null, source: (count: 3, seconds: 280.0)));

    final [added, _] = await store.queue.appendManualItems(sessionId, [
      'e',
      'e',
    ]);
    expect(await next(), (
      added: (count: 2, seconds: 20.0),
      source: (count: 3, seconds: 280.0),
    ));

    await store.setLength('b', null);
    expect(await next(), (
      added: (count: 2, seconds: 20.0),
      source: (count: 3, seconds: null),
    ));

    await store.queue.removeItem(sessionId, added);
    expect(await next(), (
      added: (count: 1, seconds: 10.0),
      source: (count: 3, seconds: null),
    ));
  });

  testWidgets('while a sync writes, the tracks to come are counted at most '
      'once in each quiet time, and the last change is counted', (
    tester,
  ) async {
    final store = await _Store.create(quietTime: burstQuietTime);
    final sessionId = await store.start(uuids: ['e', 'b']);
    final [first, last] = await store.entriesOf(sessionId);
    int reads() =>
        store.selects.countMatching((sql) => sql.contains('GROUP BY qsi.'));
    final seen = <double?>[];
    final watch = store.facts
        .watchTracksToCome(sessionId, first)
        .listen((toCome) => seen.add(toCome?.source?.seconds));
    await tester.pump();
    expect(seen, [80.0]);

    for (var write = 1; write <= 20; write++) {
      await store.setLength('b', write.toDouble());
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(reads(), 2);
    await tester.pump(burstQuietTime);
    expect((reads(), seen.last), (3, 20.0));
    await tester.pump(burstQuietTime * 4);
    expect(reads(), 3);

    // After a quiet time a change is counted at once, as is another entry.
    await store.setLength('b', 90);
    await tester.pump();
    expect((reads(), seen.last), (4, 90.0));
    final other = store.facts.watchTracksToCome(sessionId, last).listen((_) {});
    await tester.pump();
    expect(reads(), 5);

    // Nothing is read for one who has left.
    await store.setLength('b', 91);
    unawaited(watch.cancel());
    unawaited(other.cancel());
    await tester.pump(burstQuietTime);
    expect(reads(), 5);
  });

  test('nothing comes after the last entry, and nothing is known of one that '
      'is not in the queue', () async {
    final store = await _Store.create();
    final sessionId = await store.start();
    final last = (await store.entriesOf(sessionId)).last;
    final other = await store.start();
    expect(await store.facts.watchTracksToCome(sessionId, last).first, (
      added: null,
      source: null,
    ));
    expect(await store.facts.watchTracksToCome(other, last).first, isNull);
  });
}

void _originTests() {
  test('a queue of an album, a single grouping or an artist has the name of '
      'that, any other that of the library', () async {
    final store = await _Store.create();
    for (final (source, artist, album, name) in const [
      ('album', 4, 9, 'Air'),
      ('album', 4, 7, 'Ann - Singles'),
      ('artist', 4, null, 'Ann'),
      ('library', null, null, 'your library'),
      ('search', null, null, 'your library'),
    ]) {
      final sessionId = await store.start(
        source: source,
        artistId: artist,
        albumId: album,
      );
      final origin = await store.facts.watchOrigin(sessionId).first;
      expect(origin?.name, name, reason: '$source $album');
    }
    expect(await store.facts.watchOrigin(99).first, isNull);
  });

  test('the origin follows a rename, and is the library once the album or the '
      'artist has left it', () async {
    final store = await _Store.create();
    final ofAlbum = _valuesOf(
      store.facts.watchOrigin(
        await store.start(source: 'album', artistId: 3, albumId: 8),
      ),
    );
    final ofArtist = _valuesOf(
      store.facts.watchOrigin(await store.start(source: 'artist', artistId: 3)),
    );
    expect((await ofAlbum())?.name, 'Cove');
    expect((await ofArtist())?.name, 'Bo');

    await (store.db.update(store.db.albums)..where((a) => a.id.equals(8)))
        .write(const AlbumsCompanion(name: Value('Creek')));
    expect((await ofAlbum())?.name, 'Creek');
    await (store.db.update(store.db.artists)..where((a) => a.id.equals(3)))
        .write(const ArtistsCompanion(name: Value('Bea')));
    expect((await ofArtist())?.name, 'Bea');

    await applySyncTombstone(store.db, ['a', 'b']);
    // The album first has its artist renamed.
    var origin = await ofAlbum();
    while (origin is AlbumOrigin) {
      origin = await ofAlbum();
    }
    expect(origin, const LibraryOrigin());
    expect(await ofArtist(), const LibraryOrigin());
  });
}

void _nextTests() {
  test('Next goes on by one entry; at the end it goes to the first with repeat '
      'all, stays with repeat one and goes nowhere without', () async {
    final store = await _Store.create();
    final sessionId = await store.start(uuids: ['c', 'e', 'c', 'a']);
    final entries = await store.entriesOf(sessionId);
    const QueueRepeatMode off = .off, all = .all, one = .one;
    for (final (at, repeat, next) in const [
      (1, off, 'c'),
      (2, off, 'a'),
      (2, all, 'a'),
      (2, one, 'c'),
      (3, off, null),
      (3, all, 'c'),
      (3, one, 'a'),
    ]) {
      expect(
        await store.next(sessionId, entries[at], repeat),
        next,
        reason: '$repeat at $at',
      );
    }
    expect(await store.next(sessionId, 999, off), isNull);
  });

  test('while only downloads play, Next passes over what does not, also a '
      'download that this device cannot play', () async {
    final store = await _Store.create();
    final sessionId = await store.start();
    final [e, d, c, b, _] = await store.entriesOf(sessionId);
    const QueueRepeatMode off = .off, all = .all, one = .one;
    for (final (at, repeat, onDevice, next) in [
      (e, off, {'d', 'c'}, 'd'),
      (e, off, {'c'}, 'c'),
      (c, off, {'d', 'c'}, null),
      (c, all, {'d', 'c'}, 'd'),
      (c, all, {'c'}, 'c'),
      (d, all, <String>{}, null),
      (b, one, {'c'}, 'b'),
    ]) {
      expect(
        await store.next(sessionId, at, repeat, onDevice: onDevice),
        next,
        reason: '$repeat at $at with $onDevice',
      );
    }
  });
}
