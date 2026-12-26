import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/services/last_syncs.dart';

import '../../../repositories/catalog_seed.dart';
import '../sync_storage_harness.dart';

/// The times of the last syncs, the room that the downloads take and the
/// server's name.
void main() {
  _libraryProblemTests();
  _recentSyncTests();
  _albumTests();
  _storageTests();
  _serverTests();
}

// 6:04 PM, 6:03 PM and 5:58 PM on 3 December in the zone of the harness.
final _libraryEnd = DateTime.utc(2026, 12, 4, 2, 4);
final _historyEnd = DateTime.utc(2026, 12, 4, 2, 3);
final _checkEnd = DateTime.utc(2026, 12, 4, 1, 58);

/// Writes [count] tracks, of which none is on the device.
Future<void> Function(CatalogSeed) _tracks(int count) => (seed) async {
  await seed.artist(1, 'Ann');
  await seed.album(1, artistId: 1, name: 'Moth');
  for (var i = 0; i < count; i++) {
    await seed.track('t$i', artistId: 1, albumId: 1, albumName: 'Moth');
  }
};

void _recentSyncTests() {
  test('the last syncs have their times and what each found, in the order '
      'library, history, downloads', () async {
    final page = await SyncStorageHarness.open(library: _tracks(3));
    page
      ..changedDownloads = 2
      ..lastSyncs = LastSyncs(
        endedAt: {
          SyncJob.downloadCheck: _checkEnd,
          SyncJob.history: _historyEnd,
          SyncJob.library: _libraryEnd,
        },
        listensSent: 1208,
      );
    final state = await page.shows(
      (state) => state.recentSyncs.firstOrNull?.facts.length == 2,
    );
    expect(state.recentSyncs.map(textOf), [
      'Library: 3 Dec 2026, 6:04 PM · 3 tracks',
      'Listening history: 3 Dec 2026, 6:03 PM · 1,208 sent',
      'Downloads checked: 3 Dec 2026, 5:58 PM · 2 changed',
    ]);
  });

  test('a job without a known time has no line, and a number that is not known '
      'is left out', () async {
    final page = await SyncStorageHarness.open(library: _tracks(3));
    expect(page.state.recentSyncs, isEmpty);

    page.lastSyncs = LastSyncs(
      endedAt: {SyncJob.history: _historyEnd, SyncJob.downloadCheck: _checkEnd},
    );
    await page.container.pump();
    expect(page.state.recentSyncs.map(textOf), [
      'Listening history: 3 Dec 2026, 6:03 PM',
      'Downloads checked: 3 Dec 2026, 5:58 PM',
    ]);

    // The check does not look for changes, so it does not say that there are
    // none.
    page
      ..changedDownloads = 0
      ..lastSyncs = LastSyncs(endedAt: {SyncJob.downloadCheck: _checkEnd});
    await page.container.pump();
    expect(page.state.recentSyncs.map(textOf), [
      'Downloads checked: 3 Dec 2026, 5:58 PM',
    ]);
  });
}

void _libraryProblemTests() {
  test('a sync of the library that failed or was refused says why', () async {
    final page = await SyncStorageHarness.open();
    expect(page.state.libraryProblem, isNull);
    for (final (line, problem) in const [
      (
        SyncRefusedLine('The music folder is missing.'),
        'The music folder is missing.',
      ),
      (SyncingLine(), null),
      (SyncFailedLine(), "Couldn't sync your library."),
      (ListensRestoredLine(), null),
      (SyncFailedLine(), "Couldn't sync your library."),
      (NoSyncLine(), null),
    ]) {
      page.syncLine = line;
      await page.shows((state) => state.libraryProblem == problem);
    }
  });
}

/// Writes albums of the given titles, whose downloaded tracks have the given
/// sizes, with ids that go down.
Future<void> Function(CatalogSeed) _albums(Map<String?, List<int?>> albums) =>
    (seed) async {
      await seed.artist(1, 'Ann');
      var id = 40;
      for (final MapEntry(key: title, value: sizes) in albums.entries) {
        id--;
        await seed.album(id, artistId: 1, name: title);
        for (final (n, size) in sizes.indexed) {
          await seed.track(
            '$id-$n',
            artistId: 1,
            albumId: id,
            downloaded: true,
            fileSize: size,
          );
        }
      }
    };

const _five = {
  'Air': [20000000],
  'Birch': [30000000, 1000000],
  'Cedar': [50000000],
  'Dawn': [40000000],
  'Elm': [10000000],
};

const _fiveLines = [
  'Cedar: 1 track · 50 MB',
  'Dawn: 1 track · 40 MB',
  'Birch: 2 tracks · 31 MB',
  'Air: 1 track · 20 MB',
  'Elm: 1 track · 10 MB',
];

void _albumTests() {
  for (final (name, albums, lines, more) in const [
    (
      'the five largest of seven albums, and two more',
      {
        ..._five,
        'Fern': [9000000],
        'Gale': [8000000],
      },
      _fiveLines,
      2,
    ),
    ('exactly five albums, and no more', _five, _fiveLines, 0),
    (
      'two albums, the one of unknown size last and without a size',
      {
        null: [7000000, null],
        'Air': [1000],
      },
      ['Air: 1 track · 1 KB', 'Unknown album: 2 tracks'],
      0,
    ),
  ]) {
    test('by album there are $name', () async {
      final page = await SyncStorageHarness.open(library: _albums(albums));
      final state = await page.shows((state) => state.largestAlbums != null);
      expect(state.largestAlbums!.albums.map(textOf), lines);
      expect(state.largestAlbums!.moreCount, more);
    });
  }

  test('the last deleted download takes the list by album away', () async {
    final page = await SyncStorageHarness.open(
      library: _albums(const {
        'Air': [1000],
      }),
    );
    await page.shows((state) => state.largestAlbums != null);
    await page.removeDownload('39-0');
    final state = await page.shows((state) => state.largestAlbums == null);
    expect(state.largestAlbums, isNull);
  });
}

void _storageTests() {
  test('the room follows a finished and a deleted download, with the numbers '
      'of the Settings page and of the Downloads page', () async {
    final page = await SyncStorageHarness.open(library: _tracks(3));
    page.volumeBytes = 32000000000;
    page.container
      ..listen(downloadsStateProvider, (_, _) {})
      ..listen(downloadsSettingsRowsProvider, (_, _) {});

    Future<void> expectRoom(DownloadsUsage usage, String room) async {
      final state = await page.shows(
        (state) => state.usage?.trackCount == usage.trackCount,
      );
      expect((state.usage, state.volumeBytes), (usage, 32000000000));
      expect(page.container.read(downloadsStateProvider).usage, state.usage);
      final inSettings = page.container
          .read(downloadsSettingsRowsProvider)
          .whereType<ValueRow>()
          .map((row) => row.value);
      expect(inSettings, usage.trackCount == 0 ? isEmpty : [room]);
      expect(state.usage!.roomText(volumeBytes: state.volumeBytes), room);
    }

    await page.finish('t0', bytes: 5000000);
    await page.finish('t1', bytes: 7000000);
    await expectRoom(
      const DownloadsUsage(trackCount: 2, bytes: 12000000, quality: '192'),
      '12 MB of 32 GB',
    );
    await page.removeDownload('t0');
    await expectRoom(
      const DownloadsUsage(trackCount: 1, bytes: 7000000, quality: '192'),
      '7.0 MB of 32 GB',
    );
    await page.removeDownload('t1');
    await expectRoom(
      const DownloadsUsage(trackCount: 0, bytes: 0, quality: null),
      '0 bytes of 32 GB',
    );
  });
}

void _serverTests() {
  test('the server has the name of the address that the app is signed in to, '
      'also offline', () async {
    final page = await SyncStorageHarness.open(
      address: 'https://music.example.net:8443',
    );
    expect(page.state.serverName, 'music.example.net:8443');
    page.goOffline();
    await page.container.pump();
    expect(page.state.serverName, 'music.example.net:8443');
  });
}
