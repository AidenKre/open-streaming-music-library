import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/library_harness.dart' show conversionOf;
import '../../helpers/short_timers.dart';
import 'album_harness.dart';

const _loadFailed = ErrorStatus(
  message: "Couldn't load this album.",
  canRetry: true,
);
const _rowsFailed = ErrorStatus(
  message: "Couldn't load more tracks.",
  canRetry: true,
);

final _albumList = QueryList(
  ListQuery.album(const AlbumScope(artistId: 4, albumId: 9)),
);

void main() {
  _headerTests();
  _offerTests();
  _rowTests();
  _downloadMarkTests();
  _otherMarkTests();
  _changeTests();
  _pagingTests();
  _failureTests();
  _syncTests();
  _pageTests();
}

void _headerTests() {
  test('the header has the facts of the album and of all its tracks', () async {
    final h = await AlbumHarness.create();
    expect(
      (await h.open()).header,
      const AlbumHeader(
        title: 'Air',
        artist: 'Ann',
        year: 1999,
        coverArtId: 31,
        trackCount: 9,
        length: Duration(minutes: 27),
        codec: 'FLAC',
        sampleRateHz: 48000,
        downloadedCount: 3,
        downloadedBytes: 12000,
        downloadedQuality: '320 kbps',
      ),
    );
  });

  test('what is not known of an album, or differs between its tracks, is null '
      'in the header', () async {
    final h = await AlbumHarness.create();
    expect(
      (await h.open(moth)).header,
      const AlbumHeader(
        title: 'Moth',
        artist: 'Ann',
        year: null,
        coverArtId: null,
        trackCount: 2,
        length: null,
        codec: null,
        sampleRateHz: null,
        downloadedCount: 2,
        downloadedBytes: null,
        downloadedQuality: null,
      ),
    );
  });

  test('singles are named after their artist, and an album without a name has '
      'a stand-in', () async {
    final h = await AlbumHarness.create();
    expect((await h.open(singles)).header!.title, 'Ann - Singles');
    expect((await h.open(nameless)).header!.title, 'Unknown album');
  });

  test('before anything is read there is no header, nothing is offered and no '
      'reason is given', () async {
    final h = await AlbumHarness.create(offline: true);
    final state = h.listen();
    expect(state.status, const LoadingStatus());
    expect(state.header, isNull);
    expect(state.rows, isEmpty);
    expect((state.canPlay, state.playOffReason), (false, null));
    expect((state.offersDownload, state.offersDeleteDownloads), (false, false));
  });
}

void _offerTests() {
  group('Download is offered online while a track is missing, and Delete '
      'downloads while one is on the device:', () {
    for (final (onDevice, offline, offersDownload, offersDelete) in [
      (0, false, true, false),
      (3, false, true, true),
      (9, false, false, true),
      (0, true, false, false),
      (3, true, false, true),
      (9, true, false, true),
    ]) {
      test('$onDevice of 9, ${offline ? 'offline' : 'online'}', () async {
        final h = await AlbumHarness.create(
          offline: offline,
          onDevice: onDevice,
        );
        final state = await h.open();
        expect(
          (state.offersDownload, state.offersDeleteDownloads),
          (offersDownload, offersDelete),
        );
      });
    }
  });
}

void _rowTests() {
  test(
    'the rows stand in the order of the album, whatever their ids',
    () async {
      final h = await AlbumHarness.create();
      final state = await h.open();
      expect(
        [for (final row in state.rows) (row.id, row.number, row.title)],
        [
          ('i', 1, 'Song 1'),
          ('h', 2, 'Song 2'),
          ('g', 3, 'Song 3'),
          ('f', 4, 'Song 4'),
          ('e', 5, 'Song 5'),
          ('d', 6, 'Song 6'),
          ('c', 7, 'Song 7'),
          ('b', 8, 'Song 8'),
          ('a', 9, 'Song 9'),
        ],
      );
      expect(state.moreStatus, const ReadyStatus());
    },
  );

  test('a row names its artist only when that is not the one of the album, and '
      'leaves out what is not known', () async {
    final h = await AlbumHarness.create();
    final state = await h.open(moth);
    expect(state.rows, const [
      AlbumTrackRow(
        id: 'm2',
        number: null,
        title: 'Unknown track',
        length: null,
        artist: 'Ann & Bo',
        download: DownloadSaved(quality: '128 kbps'),
        offersDownload: false,
        unsupportedCodec: null,
        canPlay: true,
        isPlaying: false,
        isConverting: false,
        isSelected: false,
      ),
      AlbumTrackRow(
        id: 'm1',
        number: 1,
        title: 'Dust',
        length: Duration(minutes: 3, seconds: 20),
        artist: null,
        download: DownloadSaved(quality: 'Original'),
        offersDownload: false,
        unsupportedCodec: null,
        canPlay: true,
        isPlaying: false,
        isConverting: false,
        isSelected: false,
      ),
    ]);
  });

  test(
    'a row names the codec of a track that this device cannot play',
    () async {
      final h = await AlbumHarness.create(
        codecs: const CodecSupport({AudioCodecFamily.mp3}),
      );
      await h.writeMetadata(
        'e',
        const TrackmetadataCompanion(codec: Value('mp3')),
      );
      final state = await h.open();
      expect(state.row('f').unsupportedCodec, 'FLAC');
      expect(state.row('e').unsupportedCodec, isNull);
    },
  );
}

void _downloadMarkTests() {
  test(
    'a row follows the download of its track, and offers and starts one '
    'only while the track is neither there nor on its way',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      await h.open();
      final started = <String>[];
      for (final (name, arrange, download, isOffered)
          in <(String, FutureOr<void> Function(), RowDownload, bool)>[
            ('nothing yet', () {}, const NotDownloaded(), true),
            (
              'one that waits',
              () => h.putDownload('f', const Queued()),
              const DownloadWaiting(),
              false,
            ),
            (
              'one of which nothing has come',
              () => h.putDownload('f', const Active()),
              const DownloadRunning(progress: null),
              false,
            ),
            (
              'one under way',
              () => h.putDownload('f', const Active(progress: 0.4)),
              const DownloadRunning(progress: 0.4),
              false,
            ),
            (
              'one that failed',
              () => h.putDownload('f', const Failed(message: 'no answer')),
              const NotDownloaded(),
              true,
            ),
            (
              'one that ended well',
              () async {
                h.putDownload('f', const Completed(sizeBytes: 4000));
                await h.finishDownload('f', quality: 'original');
              },
              const DownloadSaved(quality: 'Original'),
              false,
            ),
            (
              'one that replaces a sound file',
              () => h.putDownload('f', const Active(progress: 0.4)),
              const DownloadRunning(progress: 0.4),
              false,
            ),
            (
              'a damaged file',
              () {
                h.putDownload('f', const Completed(sizeBytes: 4000));
                return h.damage('f');
              },
              const DownloadDamaged(),
              true,
            ),
            (
              'one that will replace the file',
              () => h.putDownload('f', const Queued()),
              const DownloadWaiting(),
              false,
            ),
          ]) {
        await arrange();
        final row = await h.showsRow('f', (row) => row.download == download);
        expect(row.offersDownload, isOffered, reason: name);
        if (isOffered) {
          await h.run((commands) => commands.pressRowDownload('f'));
          started.add('download track(f)');
        } else {
          h.commands().pressRowDownload('f');
          await h.container.pump();
        }
        expect(h.actions.calls, started, reason: name);
      }

      final others = h.state().rows.where((row) => row.id != 'f');
      expect(
        [for (final row in others) row.download],
        [
          for (var n = 1; n <= 3; n++) const DownloadSaved(quality: '320 kbps'),
          for (var n = 5; n <= 9; n++) const NotDownloaded(),
        ],
      );
    }),
  );

  test('offline only a track with a sound file can play, and no row offers a '
      'download', () async {
    final h = await AlbumHarness.create();
    await h.damage('g');
    final online = await h.open();
    expect(online.rows.every((row) => row.canPlay), isTrue);

    h.goOffline();
    final offline = await h.shows((state) => !state.row('f').canPlay);
    expect(
      [
        for (final row in offline.rows)
          if (row.canPlay) row.id,
      ],
      ['i', 'h'],
    );
    expect(offline.rows.any((row) => row.offersDownload), isFalse);

    h.commands()
      ..pressRowDownload('f')
      ..pressRowDownload('g');
    await h.run((commands) => commands.tapRow('i'));
    expect(h.actions.calls, ['playFrom i']);
    expect(h.actions.lists, [_albumList]);
  });
}

void _otherMarkTests() {
  test('only the current track is marked as playing, also while it is '
      'paused', () async {
    final h = await AlbumHarness.create();
    await h.open();
    List<String> playing(AlbumState state) => [
      for (final row in state.rows)
        if (row.isPlaying) row.id,
    ];
    expect(playing(h.state()), isEmpty);

    for (final (uuid, status) in [
      ('h', PlayerStatus.playing),
      ('c', PlayerStatus.paused),
    ]) {
      final track = (await h.track(uuid)).track;
      h.player.report(
        AudioState(
          playback: PlaybackSlice(currentTrack: track, status: status),
        ),
      );
      final state = await h.shows((state) => state.row(uuid).isPlaying);
      expect(playing(state), [uuid]);
    }

    h.player.report(const AudioState());
    await h.shows((state) => playing(state).isEmpty);
  });

  test(
    'a row is marked while a conversion of its track waits or runs',
    () async {
      final h = await AlbumHarness.create();
      await h.open();
      for (final (status, converting) in const [
        (ConversionQueued(), ['e']),
        (ConversionDone(), <String>[]),
        (ConversionRunning(), ['e']),
        (ConversionCancelled(), <String>[]),
      ]) {
        h.conversions.put([
          conversionOf('e', jobId: 1, status: const ConversionDone()),
          conversionOf('e', jobId: 2, status: status),
          conversionOf('m1', jobId: 3),
        ]);
        await h.container.pump();
        expect([
          for (final row in h.state().rows)
            if (row.isConverting) row.id,
        ], converting);
      }
    },
  );
}

void _changeTests() {
  test(
    'a changed title and a finished download change their row without a '
    'refresh, and leave the other rows the same objects',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      final before = await h.open();
      void expectOthersKept(AlbumState was, AlbumState now, String changed) {
        for (final (index, row) in was.rows.indexed) {
          if (row.id != changed) expect(now.rows[index], same(row));
        }
      }

      await h.retitle('e', 'Night Drive');
      expectOthersKept(
        before,
        await h.shows((state) => state.row('e').title == 'Night Drive'),
        'e',
      );

      await h.retitle('e', 'Song 5');
      final back = await h.shows((state) => state.row('e').title == 'Song 5');
      expect(back, before, reason: 'equal values make equal states');

      await h.finishDownload('f', quality: '320');
      final saved = await h.shows(
        (state) =>
            state.row('f').download == const DownloadSaved(quality: '320 kbps'),
      );
      expectOthersKept(back, saved, 'f');
      await h.shows((state) => state.header!.downloadedCount == 4);
      expect(h.session.syncs, 0);
    }),
  );

  test(
    'what was known becomes null again when the library no longer has it',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create(onDevice: 1);
      final before = await h.open();
      expect(before.header!.downloadedBytes, 4000);

      await (h.db.update(h.db.albums)
            ..where((album) => album.id.equals(air.albumId)))
          .write(const AlbumsCompanion(year: Value(null)));
      await h.writeMetadata(
        'i',
        const TrackmetadataCompanion(
          trackNumber: Value(null),
          duration: Value(null),
          codec: Value(null),
          sampleRateHz: Value(null),
        ),
      );
      await h.removeDownload('i');
      final state = await h.shows(
        (state) =>
            state.header!.downloadedCount == 0 &&
            state.header!.year == null &&
            state.row('i').download == const NotDownloaded(),
      );
      expect(
        state.header,
        const AlbumHeader(
          title: 'Air',
          artist: 'Ann',
          year: null,
          coverArtId: 31,
          trackCount: 9,
          length: null,
          codec: null,
          sampleRateHz: null,
          downloadedCount: 0,
          downloadedBytes: null,
          downloadedQuality: null,
        ),
      );
      expect((state.row('i').number, state.row('i').length), (null, null));
    }),
  );
}

void _pagingTests() {
  test('the page is loading until its first rows are there', () async {
    final h = await AlbumHarness.create();
    final answer = Completer<void>();
    h.reads.tracksGate = answer.future;
    h.listen();
    final waiting = await h.shows((state) => state.header != null);
    expect(waiting.status, const LoadingStatus());
    expect(waiting.rows, isEmpty);

    answer.complete();
    final state = await h.shows((state) => state.status == const ReadyStatus());
    expect(state.ids, airTracks);
  });

  test(
    'more rows are read once however often they are asked for before the '
    'answer, up to the last row',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      await h.seedLongAlbum();
      final first = await h.open(long);
      final page = first.rows.length;
      expect(page, lessThan(longTrackCount ~/ 2));
      expect(first.moreStatus, const LoadingStatus());

      final answer = Completer<void>();
      h.reads.tracksGate = answer.future;
      h.commands(long)
        ..loadMore()
        ..loadMore()
        ..loadMore();
      answer.complete();
      final second = await h.shows(
        (state) => state.rows.length > page,
        album: long,
      );
      expect(second.rows, hasLength(2 * page));
      expect(h.reads.rowLimits.last, 2 * page);

      while (h.state(long).moreStatus == const LoadingStatus()) {
        final count = h.state(long).rows.length;
        h.commands(long).loadMore();
        await h.shows(
          (state) =>
              state.rows.length > count ||
              state.moreStatus == const ReadyStatus(),
          album: long,
        );
      }
      expect(
        [for (final row in h.state(long).rows) row.number],
        [for (var n = 1; n <= longTrackCount; n++) n],
      );
      final reads = h.reads.rowLimits.length;
      h.commands(long).loadMore();
      await h.container.pump();
      expect(h.reads.rowLimits, hasLength(reads), reason: 'none are left');
    }),
  );

  test(
    'the rows read so far stay when something else the page shows changes',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      await h.seedLongAlbum();
      final page = (await h.open(long)).rows.length;
      h.commands(long).loadMore();
      await h.shows((state) => state.rows.length == 2 * page, album: long);
      final reads = h.reads.rowLimits.length;

      h.goOffline();
      final offline = await h.shows((state) => !state.canPlay, album: long);
      expect(offline.rows, hasLength(2 * page));
      expect(offline.status, const ReadyStatus());
      expect(h.reads.rowLimits, hasLength(reads));
    }),
  );
}

void _failureTests() {
  test(
    'a failed read of more rows keeps those there are, and a retry brings the '
    'rest',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      await h.seedLongAlbum();
      final first = await h.open(long);
      final page = first.rows.length;

      h.reads.areTracksFailing = true;
      h.commands(long).loadMore();
      final failed = await h.shows(
        (state) => state.moreStatus == _rowsFailed,
        album: long,
      );
      expect(failed.rows, first.rows);
      expect(failed.status, const ReadyStatus());
      final reads = h.reads.rowLimits.length;
      h.commands(long).loadMore();
      await h.container.pump();
      expect(h.reads.rowLimits, hasLength(reads), reason: 'only a retry reads');

      h.reads.areTracksFailing = false;
      final rowCounts = <int>[];
      h.container.listen(
        albumStateProvider(long),
        (_, state) => rowCounts.add(state.rows.length),
      );
      h.commands(long).retry();
      final rest = await h.shows(
        (state) => state.rows.length > page,
        album: long,
      );
      expect(rest.rows, hasLength(2 * page));
      expect(rest.moreStatus, const LoadingStatus());
      expect(rowCounts.every((count) => count >= page), isTrue);
    }),
  );

  test(
    'an album that cannot be read says so, and a retry brings it',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      h.reads
        ..areTracksFailing = true
        ..isSummaryFailing = true;
      h.listen();
      final failed = await h.shows((state) => state.status == _loadFailed);
      expect(failed.header, isNull);
      expect(failed.rows, isEmpty);

      h.reads
        ..areTracksFailing = false
        ..isSummaryFailing = false;
      h.commands().retry();
      final state = await h.open();
      expect(state.header!.title, 'Air');
      expect(state.ids, airTracks);
    }),
  );

  test(
    'an album whose facts cannot be read says so, and a retry brings them',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      h.reads.isSummaryFailing = true;
      h.listen();
      final failed = await h.shows((state) => state.status == _loadFailed);
      expect(failed.header, isNull);

      h.reads.isSummaryFailing = false;
      h.commands().retry();
      final state = await h.shows(
        (state) => state.status == const ReadyStatus(),
      );
      expect(state.header!.title, 'Air');
    }),
  );

  test('an album whose facts cannot be read says so while they are about to be '
      'read again without a press', () async {
    final h = await AlbumHarness.create();
    h.reads.isSummaryFailing = true;
    h.listen();
    await h.shows((state) => state.status == _loadFailed);
    expect(h.container.read(albumSummaryProvider(air)).retrying, isTrue);

    final reads = h.reads.summaryReads;
    h.reads.isSummaryFailing = false;
    h.commands().retry();
    await h.container.pump();
    expect(h.reads.summaryReads, reads + 1, reason: 'a press reads at once');
    final state = await h.shows((state) => state.status == const ReadyStatus());
    expect(state.header!.title, 'Air');
  });

  test(
    'an album whose tracks cannot be read says so, and a retry brings them',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      h.reads.areTracksFailing = true;
      h.listen();
      final failed = await h.shows(
        (state) => state.header != null && state.status == _loadFailed,
      );
      expect(failed.rows, isEmpty);

      h.reads.areTracksFailing = false;
      h.commands().retry();
      final state = await h.shows(
        (state) => state.status == const ReadyStatus(),
      );
      expect(state.ids, airTracks);
    }),
  );
}

void _syncTests() {
  test('Refresh syncs the library once, and is off offline', () async {
    final h = await AlbumHarness.create();
    expect((await h.open()).canRefresh, isTrue);
    final refreshed = h.commands().pressRefresh();
    expect(h.sync.userSyncs, hasLength(1));
    h.sync.userSyncs.single.complete(null);
    await refreshed;

    h.goOffline();
    await h.shows((state) => !state.canRefresh);
    await h.commands().pressRefresh();
    expect(h.sync.userSyncs, hasLength(1));
  });

  test('each line about the sync stands beside the rows and changes nothing '
      'else', () async {
    final h = await AlbumHarness.create();
    final before = await h.open();
    expect(before.syncLine, const NoSyncLine());
    for (final (sync, line) in const [
      (TrackSyncState(library: SyncingLine()), SyncingLine()),
      (TrackSyncState(library: SyncFailedLine()), SyncFailedLine()),
      (
        TrackSyncState(library: SyncRefusedLine('Ask the owner.')),
        SyncRefusedLine('Ask the owner.'),
      ),
      (TrackSyncState(library: ServerRestoredLine()), ServerRestoredLine()),
    ]) {
      h.sync.set(sync);
      final state = await h.shows((state) => state.syncLine == line);
      expect(state.rows, before.rows, reason: '$line');
      expect(state.header, before.header, reason: '$line');
      expect(
        (state.status, state.moreStatus),
        (before.status, before.moreStatus),
        reason: '$line',
      );
    }
  });

  test(
    'an album that leaves the library in select mode leaves the sentence, no '
    'rows and no select mode',
    withoutShortWaits(() async {
      final h = await AlbumHarness.create();
      await h.open();
      h.commands()
        ..pressSelect()
        ..tapRow('e');
      await h.shows((state) => state.selected.isNotEmpty);

      await h.removeFromLibrary(airTracks);
      final gone = await h.shows((state) => state.status is EmptyStatus);
      expect(
        gone.status,
        const EmptyStatus(message: 'This album is no longer in your library.'),
      );
      expect(gone.header, isNull);
      expect(gone.rows, isEmpty);
      expect(gone.isSelecting, isFalse);
    }),
  );
}

void _pageTests() {
  test('the name of the tab is that of the one shown, also for an album that '
      'is open on two', () async {
    final h = await AlbumHarness.create();
    final navigation = h.container.read(navigationCommandsProvider)
      ..open(const OpenAlbum(air))
      ..open(const OpenAlbum(air), tab: ShellTab.library);
    h.listen();
    for (final (tab, name) in [
      (ShellTab.library, 'Library'),
      (ShellTab.home, 'Home'),
      (ShellTab.search, 'Search'),
      (ShellTab.queue, 'Queue'),
      (ShellTab.library, 'Library'),
    ]) {
      navigation.selectTab(tab);
      await h.container.pump();
      expect(h.state().tabName, name);
    }
  });

  test('two albums that are open at once keep their own rows and '
      'selection', () async {
    final h = await AlbumHarness.create();
    await h.open();
    await h.open(moth);
    h.commands()
      ..pressSelect()
      ..tapRow('e');
    h.commands(moth)
      ..pressSelect()
      ..tapRow('m1');
    await h.container.pump();
    expect(h.state().ids, airTracks);
    expect(h.state().selected, ['e']);
    expect(h.state(moth).ids, ['m2', 'm1']);
    expect(h.state(moth).selected, ['m1']);

    h.commands().pressSelect();
    await h.shows((state) => !state.isSelecting);
    expect(h.state(moth).selected, ['m1']);
  });

  test('a page keeps its selection while it is open and not drawn, and ends '
      'when it is closed', () async {
    final h = await AlbumHarness.create();
    final navigation = h.container.read(navigationCommandsProvider)
      ..open(const OpenAlbum(air));
    await h.open();
    h.commands()
      ..pressSelect()
      ..tapRow('e');

    navigation.selectTab(ShellTab.search);
    h.leave();
    await h.container.pump();
    expect(h.container.exists(albumStateProvider(air)), isTrue);
    expect(h.listen().selected, ['e']);

    h.leave();
    navigation.selectTab(ShellTab.home);
    closeTopPage(h.container);
    await h.container.pump();
    expect(h.container.exists(albumStateProvider(air)), isFalse);
  });
}
