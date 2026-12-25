import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/download_job.dart';
import '../../helpers/library_harness.dart' show conversionOf;
import '../../helpers/short_timers.dart';
import 'library_page_harness.dart';

void main() {
  _collectionRowTests();
  _trackRowTests();
  _factsTests();
  _downloadTests();
  _unknownTests();
  _playingTests();
  _offlineTests();
}

void _collectionRowTests() {
  test('an artist has the facts of their music, without a length when that of '
      'a track is not known', () async {
    final h = await LibraryPageHarness.create();
    final state = await h.open();
    expect(
      state.row('Ann'),
      LibraryArtistRow(
        id: h.id('Ann'),
        coverArtId: 31,
        canPlay: true,
        isPlaying: false,
        download: const CollectionNotDownloaded(),
        savedCounts: (saved: 1, total: 2),
        name: 'Ann',
        facts: ArtistFacts(
          albumCount: 1,
          singleCount: 0,
          trackCount: 2,
          duration: 360,
          coverArtIds: const [31],
        ),
      ),
    );
    expect(
      (state.row('Bo') as LibraryArtistRow).facts,
      ArtistFacts(
        albumCount: 1,
        singleCount: 1,
        trackCount: 2,
        duration: null,
        coverArtIds: const [],
      ),
    );
  });

  test(
    'an album has its names, its year and its cover, and a stand-in for a '
    'name that is not known',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      final state = await h.open(MediaKind.albums);
      expect(
        state.row('Moth'),
        LibraryAlbumRow(
          id: h.id('Moth'),
          coverArtId: 31,
          canPlay: true,
          isPlaying: false,
          download: const CollectionNotDownloaded(),
          savedCounts: (saved: 1, total: 2),
          title: 'Moth',
          artist: 'Ann',
          year: 1999,
        ),
      );

      await h.writeAlbum(
        21,
        const AlbumsCompanion(name: Value(null), year: Value(null)),
      );
      final unnamed = await h.showsRows([unknownAlbumName, 'Moth', 'Air']);
      final row = unnamed.row(unknownAlbumName) as LibraryAlbumRow;
      expect((row.artist, row.year, row.coverArtId), ('Bo', null, null));
    }),
  );
}

void _trackRowTests() {
  test(
    'a track has the marks of its download, its codec and its conversion, and '
    'leaves out what is not known',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(
        codecs: const CodecSupport({AudioCodecFamily.mp3}),
      );
      await h.open(MediaKind.tracks);
      h.conversions.put([
        conversionOf('m1', jobId: 1, status: const ConversionQueued()),
        conversionOf('m2', jobId: 2, status: const ConversionDone()),
      ]);
      h.downloads.put([trackJob('m1', status: const Active(progress: 0.4))]);
      final state = await h.shows(
        (state) =>
            state.row('Ember') is LibraryTrackRow &&
            (state.row('Ember') as LibraryTrackRow).isConverting &&
            (state.row('Ember') as LibraryTrackRow).download is DownloadRunning,
      );
      expect(
        state.row('Dust'),
        LibraryTrackRow(
          id: h.id('Dust'),
          coverArtId: 31,
          canPlay: true,
          isPlaying: false,
          title: 'Dust',
          artist: 'Ann',
          album: 'Moth',
          year: 1999,
          length: const Duration(minutes: 3),
          download: const DownloadSaved(quality: '320 kbps'),
          offersDownload: false,
          unsupportedCodec: null,
          isConverting: false,
        ),
      );
      final running = state.row('Ember') as LibraryTrackRow;
      expect(running.download, const DownloadRunning(progress: 0.4));
      expect(running.offersDownload, isFalse);
      expect(running.unsupportedCodec, 'FLAC');
    }),
  );

  test(
    'a single has the marks of a track',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.retitle('s2', null);
      final state = await h.open(MediaKind.singles);
      expect(
        state.row('Unknown track'),
        LibraryTrackRow(
          id: h.id('Unknown track'),
          coverArtId: null,
          canPlay: true,
          isPlaying: false,
          title: 'Unknown track',
          artist: 'Bo',
          album: null,
          year: null,
          length: null,
          download: const NotDownloaded(),
          offersDownload: true,
          unsupportedCodec: null,
          isConverting: false,
        ),
      );
    }),
  );
}

ArtistFacts? _factsOf(LibraryRow row) => (row as LibraryArtistRow).facts;

void _factsTests() {
  test(
    'more artists are asked about once, all of them together, and those read '
    'before keep their facts meanwhile',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(hasMany: true);
      final first = await h.open();
      final page = first.rows.length;
      expect([for (final ids in h.reads.factReads) ids.length], [page]);

      final answer = Completer<void>();
      h.reads.factsGate = answer.future;
      h.commands.loadMore();
      final waiting = await h.shows((state) => state.rows.length == 2 * page);
      expect(waiting.rows.take(page).map(_factsOf), first.rows.map(_factsOf));
      expect(waiting.rows.skip(page).map(_factsOf), everyElement(isNull));

      answer.complete();
      await h.shows((state) => state.isRead);
      expect(
        [for (final ids in h.reads.factReads) ids.length],
        [page, 2 * page],
      );
      expect(h.reads.factReads.last, containsAll(<int>[4, 3, 2, 1]));
    }),
  );

  test(
    'with the filter on the facts are of what is on this device, and the '
    'number that is saved is still of all',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      h.commands.pressDownloaded();
      await h.showsRows(['Ann']);
      final state = await h.shows(
        (state) => _factsOf(state.row('Ann'))?.trackCount == 1,
      );
      expect(_factsOf(state.row('Ann'))!.duration, 180);
      expect(state.collection('Ann').savedCounts, (saved: 1, total: 2));
    }),
  );
}

/// The tabs whose rows are collections, with the rows that the tracks of Moth
/// belong to and those that the track of Dawn does.
const _collectionTabs = [
  (MediaKind.artists, 'Ann', 'Eve'),
  (MediaKind.albums, 'Moth', 'Dawn'),
];

void _downloadTests() {
  for (final (tab, name, _) in _collectionTabs) {
    test(
      'one of the ${tab.name} shows none, some or all of its tracks saved, and '
      'a download that is on its way',
      withoutShortWaits(() async {
        final h = await LibraryPageHarness.create();
        await h.open(tab);
        final job = trackJob('m1', albumId: 23, artistId: 4);
        for (final (arrange, download, counts)
            in <
              (
                FutureOr<void> Function(),
                CollectionDownload,
                ({int saved, int total}),
              )
            >[
              (() {}, const CollectionNotDownloaded(), (saved: 1, total: 2)),
              (
                () => h.downloads.put([job]),
                const CollectionDownloading(counts: (saved: 1, total: 2)),
                (saved: 1, total: 2),
              ),
              (
                () async {
                  h.downloads.put([]);
                  await h.finishDownload('m1');
                },
                const CollectionDownloaded(),
                (saved: 2, total: 2),
              ),
              (
                () async {
                  await h.removeDownload('m1');
                  await h.removeDownload('m2');
                },
                const CollectionNotDownloaded(),
                (saved: 0, total: 2),
              ),
            ]) {
          await arrange();
          final state = await h.shows(
            (state) =>
                state.collection(name).download == download &&
                state.collection(name).savedCounts == counts,
          );
          final others = state.rows.where((row) => row.id != h.id(name));
          expect([
            for (final row in others) (row as LibraryCollectionRow).download,
          ], everyElement(const CollectionNotDownloaded()));
        }
      }),
    );
  }
}

void _unknownTests() {
  for (final (tab, _, name) in _collectionTabs) {
    test(
      'what is saved of one of the ${tab.name} that a sync just brought is '
      'unknown, not none, until the sync has ended',
      withoutShortWaits(() async {
        final h = await LibraryPageHarness.create();
        await h.open(tab);
        h.sync.set(const TrackSyncState(isSyncing: true));
        await h.addEve();
        final state = await h.shows((state) => state.rowOrNull(name) != null);
        expect(state.collection(name).download, isNull);
        expect(state.collection(name).savedCounts, isNull);

        h.downloads.put([trackJob('e1', albumId: 24, artistId: 5)]);
        final running = await h.shows(
          (state) => state.collection(name).download != null,
        );
        expect(
          running.collection(name).download,
          const CollectionDownloading(counts: null),
        );
        h.downloads.put([]);
        await h.shows((state) => state.collection(name).download == null);

        h.sync.set(const TrackSyncState());
        final known = await h.shows(
          (state) => state.collection(name).download != null,
        );
        expect(
          known.collection(name).download,
          const CollectionNotDownloaded(),
        );
        expect(known.collection(name).savedCounts, (saved: 0, total: 1));
      }),
    );
  }
}

void _playingTests() {
  test('the current track marks itself, its album and its artist, also while '
      'it is paused', () async {
    final h = await LibraryPageHarness.create();
    h.listen();
    for (final (tab, uuid, status, playing) in const [
      (MediaKind.artists, 'm1', PlayerStatus.playing, ['Ann']),
      (MediaKind.albums, 'm1', PlayerStatus.paused, ['Moth']),
      (MediaKind.tracks, 'm1', PlayerStatus.playing, ['Ember']),
      (MediaKind.singles, 's3', PlayerStatus.paused, ['Coral']),
      (MediaKind.artists, 's3', PlayerStatus.playing, ['Di']),
      (MediaKind.albums, 's3', PlayerStatus.playing, <String>[]),
    ]) {
      final track = (await h.track(uuid)).track;
      h.player.report(
        AudioState(
          playback: PlaybackSlice(currentTrack: track, status: status),
        ),
      );
      await h.show(tab);
      await h.container.pump();
      expect(h.state.playing, playing, reason: '$uuid on ${tab.name}');
    }

    h.player.report(const AudioState());
    await h.show(MediaKind.tracks);
    await h.shows((state) => state.playing.isEmpty);
  });
}

void _offlineTests() {
  test(
    'offline only what has a download can play, and no track offers one',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      h.goOffline();
      await h.showsRows(['Ann']);
      h.commands.pressDownloaded();
      for (final (tab, playable) in const [
        (MediaKind.artists, ['Ann']),
        (MediaKind.albums, ['Moth']),
        (MediaKind.singles, <String>[]),
        (MediaKind.tracks, ['Dust']),
      ]) {
        await h.shows((state) => !state.isDownloadedOnly);
        final state = await h.show(tab);
        expect(state.rows.length, greaterThan(1), reason: tab.name);
        expect(
          [
            for (final name in state.names)
              if (state.row(name).canPlay) name,
          ],
          playable,
          reason: tab.name,
        );
        expect(
          state.rows.whereType<LibraryTrackRow>().any(
            (row) => row.offersDownload,
          ),
          isFalse,
        );
      }
    }),
  );
}
