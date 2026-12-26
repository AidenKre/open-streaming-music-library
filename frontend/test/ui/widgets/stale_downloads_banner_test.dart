import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/downloads_controller.dart';
import 'package:frontend/ui/widgets/stale_downloads_banner.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/test_database.dart';
import '../fake_downloads_controls.dart';

Future<void> _insertTrack(
  AppDatabase db, {
  required String uuid,
  required int revision,
  int? downloadedAtRevision,
  String codec = 'aac',
  String? downloadedCodec,
  double bitrateKbps = 192.0,
  int? downloadedBitrateKbps,
  String? title = 'My Track',
  String downloadedQuality = '192',
  String? filePath,
  int? fileSizeBytes,
}) async {
  final dto = ClientTrackDto.fromJson({
    'uuid_id': uuid,
    'created_at': 0,
    'last_updated': 0,
    'revision': revision,
    'metadata': {
      'title': title,
      'artist': 'A',
      'codec': codec,
      'duration': 1.0,
      'bitrate_kbps': bitrateKbps,
      'sample_rate_hz': 44100,
      'channels': 2,
      'has_album_art': false,
    },
  });
  await db.into(db.tracks).insert(tracksCompanionFromDto(dto));
  await db.into(db.trackmetadata).insert(trackmetadataCompanionFromDto(dto));
  await (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
    TracksCompanion(
      filePath: Value(filePath ?? '/local/$uuid.audio'),
      downloadedAtRevision: Value(downloadedAtRevision),
      downloadedCodec: Value(downloadedCodec),
      downloadedBitrateKbps: Value(downloadedBitrateKbps),
      downloadedQuality: Value(downloadedQuality),
      fileSizeBytes: Value(fileSizeBytes),
    ),
  );
}

TrackUI _downloadedTrack({
  String? downloadedCodec,
  int? downloadedBitrateKbps,
  int? fileSizeBytes,
  String codec = 'aac',
  double? bitrateKbps = 192,
}) => TrackUI(
  uuidId: 'x',
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  codec: codec,
  duration: 1,
  bitrateKbps: bitrateKbps,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
  downloadedCodec: downloadedCodec,
  downloadedBitrateKbps: downloadedBitrateKbps,
  fileSizeBytes: fileSizeBytes,
);

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late LocalCoverArtStore coverStore;
  late ApiClient api;

  setUp(() async {
    // Closed by the teardown below, ahead of the directory's deletion.
    db = testDatabase(closeAtEnd: false);
    tempDir = await Directory.systemTemp.createTemp('stale-banner-test');
    api = testApiClient(
      'http://test:8080',
      MockClient((_) async => http.Response.bytes([1], 200)),
    );
    coverStore = await LocalCoverArtStore.create(
      directoryProvider: () async => tempDir,
      apiClient: api,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  late _FlakyDownloadManager manager;

  Future<void> mount(
    WidgetTester tester, {
    bool notify = true,
    String downloadQuality = '320',
    Set<String> failingQualities = const {},
    FakeDownloadsControls? controls,
  }) {
    manager = _FlakyDownloadManager(
      failingQualities,
      apiClient: api,
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      // Offline: enqueued jobs stay queued, so a test can observe the queue
      // (and the "Re-downloading..." state) without real downloads running.
      isOfflineFn: () => true,
    );
    addTearDown(manager.dispose);
    return pumpApp(
      tester,
      const StaleDownloadsBanner(),
      scaffold: true,
      overrides: [
        databaseProvider.overrideWithValue(db),
        downloadManagerProvider.overrideWithValue(manager),
        settingsProvider.overrideWith(
          () => _FixedSettings(notify, downloadQuality),
        ),
        if (controls != null)
          downloadsControlsProvider.overrideWithValue(controls),
      ],
    );
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.text('Review'));
    await tester.pump(); // start the sheet route
    await tester.pump(const Duration(seconds: 1)); // finish its animation
  }

  /// Run the gesture and its I/O in the real async zone, awaiting the
  /// operation itself instead of guessing how many milliseconds it needs.
  Future<void> tapRedownloadAndWait(WidgetTester tester, Finder button) async {
    await tester.runAsync(() async {
      await tester.tap(button);
      expect(
        manager.redownloadDone,
        isNotNull,
        reason: 'the gesture must invoke the download controller',
      );
      await manager.redownloadDone!.timeout(const Duration(seconds: 5));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  final bannerText = find.textContaining('changed on the server since');

  /// A real on-disk "stale" file, so the re-download goes down the two-phase
  /// replacement path (which only triggers when the file exists) and `force`
  /// actually matters (an existing file at the same quality is otherwise
  /// skipped).
  String realFile(String uuid) {
    final f = File('${tempDir.path}/$uuid-stale.audio')
      ..writeAsBytesSync([1, 2, 3]);
    return f.path;
  }

  testWidgets('hidden when there are no stale downloads', (tester) async {
    await mount(tester);
    await tester.pump(); // first stream emission

    expect(find.byType(StaleDownloadsBanner), findsOneWidget);
    expect(bannerText, findsNothing);

    await teardownTree(tester);
  });

  testWidgets('shows an honest count when a download is stale', (tester) async {
    await _insertTrack(db, uuid: 'abc', revision: 6, downloadedAtRevision: 5);

    await mount(tester);
    await tester.pump();

    expect(
      find.text(
        '1 downloaded track changed on the server since you downloaded it '
        '(audio, tags, or artwork).',
      ),
      findsOneWidget,
    );

    await teardownTree(tester);
  });

  testWidgets(
    'hidden when notifyStaleDownloads is false, even with stale downloads',
    (tester) async {
      await _insertTrack(db, uuid: 'abc', revision: 6, downloadedAtRevision: 5);

      await mount(tester, notify: false);
      await tester.pump();

      expect(bannerText, findsNothing);

      await teardownTree(tester);
    },
  );

  testWidgets('turning the pref off while the banner is visible hides it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await _insertTrack(db, uuid: 'abc', revision: 6, downloadedAtRevision: 5);

    await mount(tester);
    await tester.pump();
    expect(bannerText, findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(StaleDownloadsBanner)),
    );
    await container
        .read(settingsProvider.notifier)
        .set(Setting.notifyStaleDownloads, false);
    await tester.pump();

    expect(bannerText, findsNothing);

    await teardownTree(tester);
  });

  testWidgets('the sheet shows the exact diff, rounding the master bitrate', (
    tester,
  ) async {
    await _insertTrack(
      db,
      uuid: 'abc',
      revision: 6,
      downloadedAtRevision: 5,
      codec: 'aac',
      downloadedCodec: 'flac',
      bitrateKbps: 191.6,
      downloadedBitrateKbps: 1000,
      fileSizeBytes: 5 * 1024 * 1024,
      title: 'My Favorite Song',
    );

    await mount(tester);
    await tester.pump();
    await openSheet(tester);

    expect(find.text('My Favorite Song'), findsOneWidget);
    expect(
      find.text(
        'Your download: flac, 1000 kbps, 5.0 MB  →  Server: aac, 192 kbps',
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Re-download'), findsOneWidget);
    expect(find.byTooltip('Dismiss'), findsOneWidget);

    await teardownTree(tester);
  });

  testWidgets('same codec + the server\'s truncated bitrate header reads as '
      '"Audio unchanged"', (tester) async {
    // The server sends X-Audio-Bitrate-Kbps as int(bitrate) -- truncated --
    // so a 899.7 kbps master downloads as 899 (while 899.7 rounds to 900).
    await _insertTrack(
      db,
      uuid: 'abc',
      revision: 6,
      downloadedAtRevision: 5,
      codec: 'flac',
      downloadedCodec: 'flac',
      bitrateKbps: 899.7,
      downloadedBitrateKbps: 899,
      fileSizeBytes: 30 * 1024 * 1024,
    );

    await mount(tester);
    await tester.pump();
    await openSheet(tester);

    expect(
      find.text('Audio unchanged — tags or artwork updated'),
      findsOneWidget,
    );
    expect(find.textContaining('kbps'), findsNothing);
    expect(
      find.textContaining('MB'),
      findsNothing,
      reason: 'the short-circuit wins even with a known file size',
    );

    await teardownTree(tester);
  });

  testWidgets('the diff omits the size when the download has no file size', (
    tester,
  ) async {
    await _insertTrack(
      db,
      uuid: 'abc',
      revision: 6,
      downloadedAtRevision: 5,
      codec: 'aac',
      downloadedCodec: 'flac',
      bitrateKbps: 192.0,
      downloadedBitrateKbps: 1000,
    );

    await mount(tester);
    await tester.pump();
    await openSheet(tester);

    expect(
      find.text('Your download: flac, 1000 kbps  →  Server: aac, 192 kbps'),
      findsOneWidget,
    );

    await teardownTree(tester);
  });

  group('staleDownloadDiffLabel', () {
    test('includes each known downloaded field, skipping unknown ones', () {
      expect(
        staleDownloadDiffLabel(
          _downloadedTrack(
            downloadedCodec: 'flac',
            downloadedBitrateKbps: 1000,
            fileSizeBytes: 1536 * 1024,
          ),
        ),
        'Your download: flac, 1000 kbps, 1.5 MB  →  Server: aac, 192 kbps',
      );
      expect(
        staleDownloadDiffLabel(
          _downloadedTrack(downloadedCodec: 'flac', fileSizeBytes: 512 * 1024),
        ),
        'Your download: flac, 512.0 KB  →  Server: aac, 192 kbps',
      );
      expect(
        staleDownloadDiffLabel(_downloadedTrack()),
        'Your download: ?  →  Server: aac, 192 kbps',
      );
    });

    test('an unknown (null) bitrate is omitted; a real 0 is shown', () {
      expect(
        staleDownloadDiffLabel(
          _downloadedTrack(
            downloadedCodec: 'mp3',
            downloadedBitrateKbps: 320,
            codec: 'flac',
            bitrateKbps: null,
          ),
        ),
        'Your download: mp3, 320 kbps  →  Server: flac',
      );
      expect(
        staleDownloadDiffLabel(
          _downloadedTrack(
            downloadedCodec: 'flac',
            downloadedBitrateKbps: 0,
            fileSizeBytes: 1536 * 1024,
          ),
        ),
        'Your download: flac, 0 kbps, 1.5 MB  →  Server: aac, 192 kbps',
      );
    });

    test(
      'same lossless codec is "audio unchanged" even with unknown bitrates',
      () {
        expect(
          staleDownloadDiffLabel(
            _downloadedTrack(
              downloadedCodec: 'flac',
              codec: 'flac',
              bitrateKbps: null,
            ),
          ),
          'Audio unchanged — tags or artwork updated',
        );
        expect(
          staleDownloadDiffLabel(
            _downloadedTrack(
              downloadedCodec: 'flac',
              codec: 'flac',
              bitrateKbps: 912.4,
            ),
          ),
          'Audio unchanged — tags or artwork updated',
        );
      },
    );

    test(
      'same lossy codec needs matching bitrates to be "audio unchanged"',
      () {
        expect(
          staleDownloadDiffLabel(
            _downloadedTrack(
              downloadedCodec: 'aac',
              downloadedBitrateKbps: 191,
              bitrateKbps: 191.8,
            ),
          ),
          'Audio unchanged — tags or artwork updated',
        );
        expect(
          staleDownloadDiffLabel(
            _downloadedTrack(
              downloadedCodec: 'aac',
              downloadedBitrateKbps: 256,
            ),
          ),
          'Your download: aac, 256 kbps  →  Server: aac, 192 kbps',
        );
        // Unknown lossy bitrate: can't claim the audio is unchanged.
        expect(
          staleDownloadDiffLabel(_downloadedTrack(downloadedCodec: 'aac')),
          'Your download: aac  →  Server: aac, 192 kbps',
        );
      },
    );
  });

  testWidgets(
    'dismissing the last stale track removes its row and the banner',
    (tester) async {
      await _insertTrack(
        db,
        uuid: 'abc',
        revision: 6,
        downloadedAtRevision: 5,
        title: 'Only One',
      );

      await mount(tester);
      await tester.pump();
      await openSheet(tester);
      expect(find.text('Only One'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pump(const Duration(seconds: 1));

      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.staleDismissedAtRevision, 6);
      expect(find.text('Only One'), findsNothing);
      expect(find.text('Nothing to review'), findsOneWidget);
      expect(bannerText, findsNothing);

      await teardownTree(tester);
    },
  );

  testWidgets(
    'Re-download queues a forced replacement at the stored quality and then '
    'shows Re-downloading...',
    (tester) async {
      final stalePath = realFile('abc');
      await _insertTrack(
        db,
        uuid: 'abc',
        revision: 6,
        downloadedAtRevision: 5,
        filePath: stalePath,
      );

      await mount(tester, downloadQuality: 'original');
      await tester.pump();
      await openSheet(tester);

      await tapRedownloadAndWait(tester, find.byTooltip('Re-download'));

      final job = manager.state.jobs.single;
      expect(job.uuidId, 'abc');
      expect(job.quality, '192', reason: 'the stored downloadedQuality');
      expect(job.isQueued, isTrue);
      expect(
        job.replacesFilePath,
        stalePath,
        reason:
            'forced two-phase replacement of the existing same-quality '
            'file (without force it would be skipped as already downloaded)',
      );
      expect(find.text('Re-download queued'), findsOneWidget);
      expect(find.text('Re-downloading…'), findsOneWidget);
      expect(
        find.byTooltip('Re-download'),
        findsNothing,
        reason: 'no second Re-download while one is pending',
      );

      await teardownTree(tester);
    },
  );

  testWidgets(
    'Re-download falls back to the current download-quality setting when '
    'the stored quality is no longer a valid preset',
    (tester) async {
      await _insertTrack(
        db,
        uuid: 'abc',
        revision: 6,
        downloadedAtRevision: 5,
        downloadedQuality: 'not-a-preset',
      );

      await mount(tester, downloadQuality: '320');
      await tester.pump();
      await openSheet(tester);

      await tapRedownloadAndWait(tester, find.byTooltip('Re-download'));

      expect(manager.state.jobs.single.quality, '320');
      expect(find.text('Re-download queued'), findsOneWidget);

      await teardownTree(tester);
    },
  );

  testWidgets('many stale rows render without overflow and scroll', (
    tester,
  ) async {
    for (var i = 0; i < 15; i++) {
      await _insertTrack(
        db,
        uuid: 'u${i.toString().padLeft(2, '0')}',
        revision: 6,
        downloadedAtRevision: 5,
        title: 'Track ${i.toString().padLeft(2, '0')}',
      );
    }

    await mount(tester);
    await tester.pump();
    await openSheet(tester);

    expect(tester.takeException(), isNull);
    final lastRow = find.text('Track 14');
    await tester.scrollUntilVisible(
      lastRow,
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    expect(lastRow.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);

    await teardownTree(tester);
  });

  testWidgets('Re-download all queues every stale track', (tester) async {
    final pathA = realFile('a');
    final pathB = realFile('b');
    await _insertTrack(
      db,
      uuid: 'a',
      revision: 6,
      downloadedAtRevision: 5,
      filePath: pathA,
    );
    await _insertTrack(
      db,
      uuid: 'b',
      revision: 6,
      downloadedAtRevision: 5,
      downloadedQuality: 'original',
      filePath: pathB,
    );

    await mount(tester);
    await tester.pump();
    await openSheet(tester);

    await tapRedownloadAndWait(tester, find.text('Re-download all'));

    final jobs = {
      for (final j in manager.state.jobs)
        j.uuidId: (j.quality, j.replacesFilePath),
    };
    expect(jobs, {'a': ('192', pathA), 'b': ('original', pathB)});
    expect(find.text('Re-downloading…'), findsNWidgets(2));
    expect(find.text('Re-download queued'), findsOneWidget);

    await teardownTree(tester);
  });

  // An internal ID is never shown to a person.
  testWidgets('a stale track without a title reads "Unknown track", never '
      'its ID', (tester) async {
    const id = '3f2c9a00-0000-4000-8000-000000000001';
    await _insertTrack(
      db,
      uuid: id,
      revision: 6,
      downloadedAtRevision: 5,
      title: null,
      filePath: realFile(id),
    );
    await mount(tester);
    await tester.pump();
    await openSheet(tester);
    expect(find.text('Unknown track'), findsOneWidget);
    expect(find.textContaining(id), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('a failed Re-download shows the "Couldn\'t queue" snackbar', (
    tester,
  ) async {
    await _insertTrack(
      db,
      uuid: 'abc',
      revision: 6,
      downloadedAtRevision: 5,
      filePath: realFile('abc'),
    );

    await mount(tester, failingQualities: {'192'});
    await tester.pump();
    await openSheet(tester);

    await tapRedownloadAndWait(tester, find.byTooltip('Re-download'));

    expect(manager.state.jobs, isEmpty);
    // No "Try again.".
    expect(find.text("Couldn't queue re-download."), findsOneWidget);
    expect(find.text('Re-download queued'), findsNothing);
    expect(
      find.byTooltip('Re-download'),
      findsOneWidget,
      reason: 'the row stays actionable, not stuck "Re-downloading…"',
    );

    await teardownTree(tester);
  });

  testWidgets(
    'Re-download all with one failing quality group still queues the rest '
    'and reports the partial failure',
    (tester) async {
      await _insertTrack(
        db,
        uuid: 'a',
        revision: 6,
        downloadedAtRevision: 5,
        filePath: realFile('a'),
      );
      await _insertTrack(
        db,
        uuid: 'b',
        revision: 6,
        downloadedAtRevision: 5,
        downloadedQuality: 'original',
        filePath: realFile('b'),
      );

      // The first group ('192', inserted first) fails; 'original' must still
      // be queued after it.
      await mount(tester, failingQualities: {'192'});
      await tester.pump();
      await openSheet(tester);

      await tapRedownloadAndWait(tester, find.text('Re-download all'));

      expect(manager.state.jobs.map((j) => j.uuidId), ['b']);
      expect(
        find.text("Couldn't queue re-download for 1 of 2 tracks."),
        findsOneWidget,
      );
      expect(find.text('Re-download queued'), findsNothing);
      expect(find.text('Re-downloading…'), findsOneWidget);

      await teardownTree(tester);
    },
  );

  testWidgets('Dismiss all clears the list and the banner', (tester) async {
    await _insertTrack(db, uuid: 'a', revision: 6, downloadedAtRevision: 5);
    await _insertTrack(db, uuid: 'b', revision: 9, downloadedAtRevision: 5);

    await mount(tester);
    await tester.pump();
    await openSheet(tester);

    await tester.tap(find.text('Dismiss all'));
    await tester.pump(const Duration(seconds: 1));

    final dismissed = {
      for (final r in await db.select(db.tracks).get())
        r.uuidId: r.staleDismissedAtRevision,
    };
    expect(dismissed, {'a': 6, 'b': 9});
    expect(find.text('Nothing to review'), findsOneWidget);
    expect(bannerText, findsNothing);

    await teardownTree(tester);
  });

  testWidgets('sheet actions go through DownloadsControls', (tester) async {
    await _insertTrack(
      db,
      uuid: 'a',
      revision: 6,
      downloadedAtRevision: 5,
      filePath: realFile('a'),
    );
    final controls = FakeDownloadsControls();
    await mount(tester, controls: controls);
    await tester.pump();
    await openSheet(tester);
    await tester.tap(find.byTooltip('Re-download'));
    await tester.pump();
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pump();
    await tester.tap(find.text('Re-download all'));
    await tester.pump();
    await tester.tap(find.text('Dismiss all'));
    await tester.pump();
    expect(controls.calls, [
      'redownload a',
      'dismiss a',
      'redownload a',
      'dismissAll a',
    ]);
    await teardownTree(tester);
  });
}

/// Throws from [enqueueTracksAtQuality] for the listed qualities.
class _FlakyDownloadManager extends DownloadManager {
  _FlakyDownloadManager(
    this._failing, {
    required super.apiClient,
    required super.db,
    required super.coverArtStore,
    required super.directoryProvider,
    required super.isOfflineFn,
  });
  final Set<String> _failing;
  Future<int>? redownloadDone;

  @override
  Future<int> redownloadStale(
    List<TrackUI> tracks, {
    required String fallbackQuality,
  }) => redownloadDone = super.redownloadStale(
    tracks,
    fallbackQuality: fallbackQuality,
  );

  @override
  Future<DownloadResult> enqueueTracksAtQuality(
    List<TrackUI> tracks, {
    required String quality,
    bool force = false,
  }) async {
    if (_failing.contains(quality)) throw StateError('enqueue failed');
    return super.enqueueTracksAtQuality(tracks, quality: quality, force: force);
  }
}

class _FixedSettings extends SettingsNotifier {
  _FixedSettings(this._notify, this._downloadQuality);
  final bool _notify;
  final String _downloadQuality;

  @override
  Future<AppSettings> build() async {
    return const AppSettings()
        .withValue(Setting.downloadQuality, _downloadQuality)
        .withValue(Setting.notifyStaleDownloads, _notify);
  }
}
