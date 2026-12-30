import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/picked_items.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/browse/library_selection.dart';

import '../../helpers/library_seed.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import '../../helpers/steered_reads.dart';
import '../../helpers/sync_tombstone.dart';
import '../../helpers/test_database.dart';

/// Ann (4) has the album Moth (23) with m2 before m1, Bo (3) the albums Zinc
/// (21) with z1 and Kite (25) with k1 and k2 and the single s2, and Cy (2) the
/// album Air (22) with a1 and the single s1. Only m1, s2 and k1 are downloaded.
const _library = [
  SeedTrack(
    uuid: 'm1',
    title: 'm1',
    artistId: 4,
    artist: 'Ann',
    albumId: 23,
    album: 'Moth',
    trackNumber: 2,
    downloaded: true,
  ),
  SeedTrack(
    uuid: 'm2',
    title: 'm2',
    artistId: 4,
    artist: 'Ann',
    albumId: 23,
    album: 'Moth',
  ),
  SeedTrack(
    uuid: 'z1',
    title: 'z1',
    artistId: 3,
    artist: 'Bo',
    albumId: 21,
    album: 'Zinc',
  ),
  SeedTrack(
    uuid: 'k1',
    title: 'k1',
    artistId: 3,
    artist: 'Bo',
    albumId: 25,
    album: 'Kite',
    downloaded: true,
  ),
  SeedTrack(
    uuid: 'k2',
    title: 'k2',
    artistId: 3,
    artist: 'Bo',
    albumId: 25,
    album: 'Kite',
    trackNumber: 2,
  ),
  SeedTrack(
    uuid: 's2',
    title: 's2',
    artistId: 3,
    artist: 'Bo',
    albumId: 12,
    albumIsSingles: true,
    downloaded: true,
  ),
  SeedTrack(
    uuid: 'a1',
    title: 'a1',
    artistId: 2,
    artist: 'Cy',
    albumId: 22,
    album: 'Air',
  ),
  SeedTrack(
    uuid: 's1',
    title: 's1',
    artistId: 2,
    artist: 'Cy',
    albumId: 11,
    albumIsSingles: true,
  ),
];

/// A selection over [_library].
class _Rig {
  _Rig._();

  static Future<_Rig> create() async {
    final rig = _Rig._();
    await seedLibrary(rig.db, _library);
    addTearDown(rig.selection.dispose);
    addTearDown(rig._changes.close);
    return rig;
  }

  final db = testDatabase();
  late final reads = SteeredReads(db);
  final _changes = StreamController<void>.broadcast(sync: true);

  /// How often the selection told of a change.
  int told = 0;
  late final selection = LibrarySelection(
    reads,
    onChanged: () {
      told++;
      _changes.add(null);
    },
  );

  Future<LibraryItem> item(MediaKind kind, String name) async {
    final query = ListQuery(kind: kind);
    switch (kind) {
      case MediaKind.artists:
        final rows = await reads.watchArtistRows(query).first;
        return ArtistItem(rows.singleWhere((row) => row.name == name));
      case MediaKind.albums:
        final rows = await reads.watchAlbumRows(query).first;
        return AlbumItem(rows.singleWhere((row) => row.name == name));
      case MediaKind.singles || MediaKind.tracks:
        final rows = await reads.watchTrackRows(query).first;
        return TrackItem(rows.singleWhere((row) => row.title == name));
    }
  }

  Future<void> toggle(MediaKind kind, String name) async =>
      selection.toggle(kind, await item(kind, name));

  Future<void> show(MediaKind kind, List<String> names) async => selection
      .showRows(kind, [for (final name in names) await item(kind, name)]);

  PickedItems get summary => selection.summary(filter: .all);

  /// The first summary with [tracks] and [downloaded].
  Future<void> counts(
    int tracks,
    int downloaded, {
    LibraryFilter filter = .all,
  }) =>
      waitForEmission<PickedItems>(
        subscribe: (onValue) {
          void look() => onValue(selection.summary(filter: filter));
          final listening = _changes.stream.listen((_) => look());
          look();
          return () => unawaited(listening.cancel());
        },
        matches: (now) =>
            now.trackCount == tracks && now.downloadedCount == downloaded,
      ).timeout(
        const Duration(seconds: 10),
        onTimeout: () => fail(
          'It stayed at '
          '${selection.summary(filter: filter).fields}',
        ),
      );

  Future<List<String>> tracks([LibraryFilter filter = .all]) =>
      _uuids(selection.trackReader(filter: filter));

  /// The uuids of the tracks that are known to be picked.
  List<String>? known(LibraryFilter filter) =>
      selection.tracks(filter: filter)?.map((track) => track.uuidId).toList();

  Future<void> setCodec(String uuid, String codec) =>
      (db.update(db.trackmetadata)..where((track) => track.uuidId.equals(uuid)))
          .write(TrackmetadataCompanion(codec: Value(codec)));

  Future<void> setDownloaded(String uuid, {required bool isDownloaded}) =>
      (db.update(db.tracks)..where((track) => track.uuidId.equals(uuid))).write(
        TracksCompanion(filePath: Value(isDownloaded ? '/local/$uuid' : null)),
      );
}

Future<List<String>> _uuids(Future<List<TrackUI>> Function() read) async => [
  for (final track in await read()) track.uuidId,
];

void main() {
  _orderTests();
  _countTests();
  _unknownTests();
  _filterTests();
  _eachFilterTests();
  _refusedTests();
  _liveTests();
  _goneTests();
  _failureTests();
  _stepTests();
  _filteredStepTests();
}

void _orderTests() {
  test(
    'the tracks stand kind by kind, the shown rows in their order before the '
    'others as they were picked, each track once',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      for (final name in ['k2', 's2', 'k1', 'm1']) {
        await rig.toggle(MediaKind.tracks, name);
      }
      for (final name in ['s1', 's2']) {
        await rig.toggle(MediaKind.singles, name);
      }
      for (final name in ['Moth', 'Air', 'Zinc']) {
        await rig.toggle(MediaKind.albums, name);
      }
      await rig.toggle(MediaKind.artists, 'Ann');
      await rig.show(MediaKind.albums, ['Kite', 'Zinc', 'Air']);
      await rig.show(MediaKind.tracks, ['z1', 'k1']);
      final expected = ['m2', 'm1', 'z1', 'a1', 's1', 's2', 'k1', 'k2'];
      expect(await rig.tracks(), expected);

      final before = rig.selection.trackReader(filter: .all);
      await rig.show(MediaKind.albums, ['Air', 'Zinc']);
      await rig.toggle(MediaKind.singles, 's1');
      await rig.toggle(MediaKind.singles, 's1');
      await rig.toggle(MediaKind.artists, 'Ann');
      expect(await rig.tracks(), [
        'a1',
        'z1',
        'm2',
        'm1',
        's2',
        's1',
        'k1',
        'k2',
      ]);
      expect(await _uuids(before), expected, reason: 'taken before that');
    }),
  );
}

void _countTests() {
  test(
    'a track inside a picked album or artist counts once, and the rows are '
    'counted by their kind',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.toggle(MediaKind.albums, 'Moth');
      await rig.toggle(MediaKind.tracks, 'm1');
      await rig.toggle(MediaKind.tracks, 's2');
      await rig.toggle(MediaKind.singles, 's2');
      await rig.counts(3, 2);
      expect(rig.summary.counts, {
        MediaKind.albums: 1,
        MediaKind.singles: 1,
        MediaKind.tracks: 2,
      });

      await rig.toggle(MediaKind.artists, 'Ann');
      await rig.counts(3, 2);
      await rig.toggle(MediaKind.albums, 'Moth');
      await rig.toggle(MediaKind.artists, 'Ann');
      await rig.counts(2, 2);
      expect(rig.selection.idsOf(MediaKind.tracks), {'m1', 's2'});
      expect(rig.selection.idsOf(MediaKind.albums), isEmpty);
    }),
  );
}

void _unknownTests() {
  test(
    'the number of tracks is unknown, never 0, until those of an album are '
    'read, and an answer to an earlier pick is dropped',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.toggle(MediaKind.tracks, 'z1');
      expect(rig.summary.trackCount, 1, reason: 'nothing has to be read');
      await rig.counts(1, 0);

      final first = Completer<void>();
      final second = Completer<void>();
      rig.reads.pickedGate = first.future;
      await rig.toggle(MediaKind.albums, 'Moth');
      rig.reads.pickedGate = second.future;
      await rig.toggle(MediaKind.albums, 'Kite');
      expect(rig.summary.trackCount, isNull);
      expect(rig.summary.downloadedCount, isNull);
      expect(rig.summary.counts, {MediaKind.albums: 2, MediaKind.tracks: 1});

      final told = rig.told;
      first.complete();
      await turnsUntil(
        () => rig.reads.openPicks == 1,
        reason: 'the end of the read for one album',
      );
      expect(rig.told, told);
      expect(rig.summary.trackCount, isNull);
      second.complete();
      await rig.counts(5, 2);
    }),
  );

  test(
    'an album picked again after everything was unpicked is unknown until it '
    'is read again',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.toggle(MediaKind.albums, 'Moth');
      await rig.counts(2, 1);
      await rig.toggle(MediaKind.albums, 'Moth');
      final gate = Completer<void>();
      rig.reads.pickedGate = gate.future;
      await rig.toggle(MediaKind.albums, 'Moth');
      expect(rig.summary.trackCount, isNull);
      gate.complete();
      await rig.counts(2, 1);
    }),
  );

  test(
    'an answer after everything was unpicked, or after the end, brings '
    'nothing back',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      final gate = Completer<void>();
      rig.reads.pickedGate = gate.future;
      await rig.toggle(MediaKind.albums, 'Moth');
      rig.selection.clear();
      expect(rig.summary.trackCount, 0);
      await rig.toggle(MediaKind.albums, 'Kite');
      rig.selection.dispose();
      final told = rig.told;
      gate.complete();
      await turnsUntil(() => rig.reads.openPicks == 0, reason: 'no read');
      expect(rig.told, told);
      rig.selection.clear();
      expect(rig.told, told);
    }),
  );
}

void _filterTests() {
  test(
    'with the filter an artist or album is its downloaded tracks, one without '
    'any is 0 tracks, and a picked track counts whether downloaded or not',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.toggle(MediaKind.albums, 'Air');
      await rig.counts(0, 0, filter: .downloaded);
      expect(rig.selection.summary(filter: .downloaded).counts, {
        MediaKind.albums: 1,
      });
      expect(await rig.tracks(.downloaded), isEmpty);

      await rig.toggle(MediaKind.artists, 'Bo');
      await rig.toggle(MediaKind.tracks, 'm2');
      await rig.counts(3, 2, filter: .downloaded);
      expect(await rig.tracks(.downloaded), ['k1', 's2', 'm2']);
      await rig.counts(6, 2);
    }),
  );
}

void _eachFilterTests() {
  test(
    'a picked album or artist is those of its tracks that the filter keeps, '
    'each once, and a picked track is itself with every filter',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.setCodec('k1', 'mp3');
      await rig.setCodec('a1', 'mp3');
      await rig.setCodec('m1', 'FLAC');
      await rig.toggle(MediaKind.artists, 'Ann');
      await rig.toggle(MediaKind.albums, 'Moth');
      await rig.toggle(MediaKind.albums, 'Kite');
      await rig.toggle(MediaKind.tracks, 'a1');
      await rig.toggle(MediaKind.tracks, 's2');
      for (final (filter, tracks, downloads) in const [
        (LibraryFilter.all, ['m2', 'm1', 'k1', 'k2', 'a1', 's2'], 3),
        (LibraryFilter.downloaded, ['m1', 'k1', 'a1', 's2'], 3),
        (LibraryFilter.notOnDevice, ['m2', 'k2', 'a1', 's2'], 1),
        (LibraryFilter.flacOnly, ['m2', 'm1', 'k2', 'a1', 's2'], 2),
      ]) {
        expect(await rig.tracks(filter), tracks, reason: filter.name);
        await rig.counts(tracks.length, downloads, filter: filter);
        expect(rig.known(filter), unorderedEquals(tracks), reason: filter.name);
      }
    }),
  );
}

void _refusedTests() {
  test(
    'where downloaded tracks are not taken one cannot be picked, and one whose '
    'download ends is no longer picked; its album stays',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      rig.selection.clear(takesDownloaded: false);
      final revision = rig.selection.revision;
      await rig.toggle(MediaKind.tracks, 'm1');
      await rig.toggle(MediaKind.singles, 's2');
      expect(rig.selection.isEmpty, isTrue);
      expect(rig.selection.revision, revision);

      await rig.toggle(MediaKind.tracks, 'm2');
      await rig.toggle(MediaKind.tracks, 'z1');
      await rig.toggle(MediaKind.albums, 'Moth');
      await rig.counts(3, 1);
      await rig.setDownloaded('m2', isDownloaded: true);
      await rig.counts(3, 2);
      expect(rig.selection.idsOf(MediaKind.tracks), {'z1'});
      expect(rig.selection.idsOf(MediaKind.albums), {'23'});

      rig.selection.clear();
      await rig.toggle(MediaKind.tracks, 'm1');
      expect(rig.selection.idsOf(MediaKind.tracks), {'m1'});
    }),
  );
}

void _liveTests() {
  test(
    'the number of downloads follows one that ends and one that is deleted, '
    'counts each track once and leaves out a damaged one',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.toggle(MediaKind.artists, 'Ann');
      await rig.toggle(MediaKind.albums, 'Moth');
      await rig.toggle(MediaKind.tracks, 'm2');
      await rig.counts(2, 1);
      await rig.setDownloaded('z1', isDownloaded: true);
      await rig.setDownloaded('m2', isDownloaded: true);
      await rig.counts(2, 2);
      await rig.setDownloaded('m1', isDownloaded: false);
      await rig.counts(2, 1);
      await rig.db
          .update(rig.db.tracks)
          .write(const TracksCompanion(damagedFilePath: Value('/local/m2')));
      await rig.counts(2, 0);
    }),
  );
}

void _goneTests() {
  test(
    'what leaves the library is no longer picked, and the user has not '
    'changed the picks by that',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.toggle(MediaKind.artists, 'Ann');
      await rig.toggle(MediaKind.albums, 'Kite');
      await rig.toggle(MediaKind.albums, 'Air');
      await rig.toggle(MediaKind.tracks, 'z1');
      await rig.toggle(MediaKind.tracks, 'k1');
      await rig.counts(6, 2);
      final revision = rig.selection.revision;

      await applySyncTombstone(rig.db, ['m1', 'm2', 'a1', 'k1']);
      await rig.counts(2, 0);
      expect(rig.summary.counts, {MediaKind.albums: 1, MediaKind.tracks: 1});
      expect(rig.selection.idsOf(MediaKind.albums), {'25'});
      expect(rig.selection.idsOf(MediaKind.tracks), {'z1'});
      expect(rig.selection.revision, revision);
      await applySyncTombstone(rig.db, ['z1', 'k2']);
      await rig.counts(0, 0);
      expect(rig.selection.isEmpty, isTrue);
    }),
  );

  test(
    'an album that the library lists only for the tracks of a guest stays '
    'picked, with no tracks',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.toggle(MediaKind.albums, 'Air');
      await rig.counts(1, 0);
      await (rig.db.update(rig.db.trackmetadata)
            ..where((track) => track.uuidId.equals('a1')))
          .write(const TrackmetadataCompanion(artistId: Value(3)));
      await rig.counts(0, 0);
      expect(rig.selection.idsOf(MediaKind.albums), {'22'});
    }),
  );
}

void _failureTests() {
  test(
    'after a failed read the number is unknown and the picks stay, until the '
    'next one',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      rig.reads.arePicksFailing = true;
      await rig.toggle(MediaKind.albums, 'Moth');
      await turnsUntil(() => rig.reads.pickAnswers == 1, reason: 'a failure');
      expect(rig.summary.trackCount, isNull);
      expect(rig.selection.idsOf(MediaKind.albums), {'23'});
      rig.reads.arePicksFailing = false;
      await rig.toggle(MediaKind.tracks, 'z1');
      await rig.counts(3, 1);
    }),
  );
}

/// The tracks of each row a step can pick, written by hand from [_library].
const _tracksOfRow = {
  (MediaKind.artists, 'Ann'): {'m1', 'm2'},
  (MediaKind.artists, 'Bo'): {'z1', 'k1', 'k2', 's2'},
  (MediaKind.albums, 'Moth'): {'m1', 'm2'},
  (MediaKind.albums, 'Kite'): {'k1', 'k2'},
  (MediaKind.albums, 'Air'): {'a1'},
  (MediaKind.singles, 's2'): {'s2'},
  (MediaKind.tracks, 's2'): {'s2'},
  (MediaKind.tracks, 'k2'): {'k2'},
};

void _stepTests() {
  test(
    'over many picks and unpicks a number that is shown is always that of the '
    'picks of that moment',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      final items = {
        for (final (kind, name) in _tracksOfRow.keys)
          (kind, name): await rig.item(kind, name),
      };
      final random = Random(5);
      final picked = <(MediaKind, String)>{};
      for (var step = 0; step < 80; step++) {
        final row = items.keys.elementAt(random.nextInt(items.length));
        if (!picked.remove(row)) picked.add(row);
        rig.selection.toggle(row.$1, items[row]!);
        final tracks = {for (final row in picked) ..._tracksOfRow[row]!};
        final downloaded = tracks.intersection({'m1', 'k1', 's2'});
        final PickedItems(:trackCount, :downloadedCount) = rig.summary;
        expect(trackCount, anyOf(isNull, tracks.length), reason: '$picked');
        expect(downloadedCount, anyOf(isNull, downloaded.length));
        if (random.nextBool()) {
          await rig.counts(tracks.length, downloaded.length);
        }
      }
    }),
  );
}

/// Those of the tracks of [_library] that each filter keeps, with k1 and a1 as
/// MP3.
const _kept = {
  LibraryFilter.all: {'m1', 'm2', 'z1', 'k1', 'k2', 's2', 'a1', 's1'},
  LibraryFilter.downloaded: {'m1', 'k1', 's2'},
  LibraryFilter.notOnDevice: {'m2', 'z1', 'k2', 'a1', 's1'},
  LibraryFilter.flacOnly: {'m1', 'm2', 'z1', 'k2', 's2', 's1'},
};

void _filteredStepTests() {
  test(
    'over many picks and changes of the filter the known tracks are always '
    'those of the picks and the filter of that moment',
    withoutShortWaits(() async {
      final rig = await _Rig.create();
      await rig.setCodec('k1', 'mp3');
      await rig.setCodec('a1', 'mp3');
      final items = {
        for (final (kind, name) in _tracksOfRow.keys)
          (kind, name): await rig.item(kind, name),
      };
      final random = Random(9);
      final picked = <(MediaKind, String)>{};
      for (var step = 0; step < 60; step++) {
        final row = items.keys.elementAt(random.nextInt(items.length));
        if (!picked.remove(row)) picked.add(row);
        rig.selection.toggle(row.$1, items[row]!);
        final filter = LibraryFilter.values[random.nextInt(4)];
        final expected = {
          for (final (kind, name) in picked)
            ...switch (kind) {
              MediaKind.artists || MediaKind.albums =>
                _tracksOfRow[(kind, name)]!.intersection(_kept[filter]!),
              MediaKind.singles || MediaKind.tracks => {name},
            },
        };
        final known = rig.known(filter);
        if (known != null) expect(known.toSet(), expected, reason: '$picked');
        if (random.nextBool()) {
          final downloads = expected.intersection(
            _kept[LibraryFilter.downloaded]!,
          );
          await rig.counts(expected.length, downloads.length, filter: filter);
          expect(rig.known(filter), unorderedEquals(expected));
        }
      }
    }),
  );
}
