import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/ui/downloading_page.dart';
import 'package:frontend/ui/downloads_controller.dart';

import '../helpers/pump_app.dart';
import '../helpers/spy_inner_client.dart';
import '../helpers/test_database.dart';
import 'fake_downloads_controls.dart';

TrackUI _track(String uuid, {bool untitled = false}) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  title: untitled ? null : 'Title $uuid',
  artist: 'Artist',
  duration: 120,
  bitrateKbps: 320,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

Future<void> _insertTrack(AppDatabase db, String uuid) async {
  await db
      .into(db.tracks)
      .insert(
        TracksCompanion.insert(
          uuidId: uuid,
          createdAt: 0,
          lastUpdated: 0,
          revision: 1,
        ),
      );
  await db
      .into(db.trackmetadata)
      .insert(
        TrackmetadataCompanion.insert(
          uuidId: uuid,
          duration: const Value(120),
          bitrateKbps: const Value(320),
          sampleRateHz: const Value(44100),
          channels: const Value(2),
          hasAlbumArt: const Value(false),
        ),
      );
}

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late LocalCoverArtStore coverStore;
  late SwapClient transport;
  late ApiClient api;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    tempDir = await Directory.systemTemp.createTemp('downloading-page-test');
    transport = SwapClient(
      MockClient((_) async => http.Response.bytes([1], 200)),
    );
    api = testApiClient('http://test:8080', transport);
    coverStore = await LocalCoverArtStore.create(
      directoryProvider: () async => tempDir,
      apiClient: api,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  DownloadManager buildManager({required http.Client client}) {
    transport.inner = client;
    return DownloadManager(
      apiClient: api,
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
    );
  }

  List<Override> overridesFor(
    DownloadManager manager, {
    FakeDownloadsControls? controls,
  }) => [
    downloadManagerProvider.overrideWithValue(manager),
    if (controls != null) downloadsControlsProvider.overrideWithValue(controls),
  ];

  testWidgets('shows empty state when no jobs', (tester) async {
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    // ChangeNotifierProvider.overrideWith handles disposal at scope teardown.

    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(manager),
    );
    expect(find.text('No downloads yet.'), findsOneWidget);
    expect(find.text('Clear'), findsNothing);
  });

  testWidgets(
    'renders a Finished section after completion and Clear empties it',
    (tester) async {
      await _insertTrack(db, 'abc');
      final manager = buildManager(
        client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      );
      // ChangeNotifierProvider.overrideWith handles disposal at scope teardown.

      // Await the real file work outside the widget test's fake async zone.
      await tester.runAsync(() async {
        await manager.enqueueTracks([_track('abc')], quality: '320');
        await _waitForDownloads(manager);
      });

      await pumpApp(
        tester,
        const DownloadingPage(),
        overrides: overridesFor(manager),
      );
      expect(find.text('Finished'), findsOneWidget);
      expect(find.text('Title abc'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);

      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();

      expect(find.text('No downloads yet.'), findsOneWidget);
    },
  );

  testWidgets('failed downloads render under Finished with an error icon', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      // Throw so the catch-block populates errorMessage on the job.
      client: MockClient((_) async => throw Exception('boom')),
    );
    // ChangeNotifierProvider.overrideWith handles disposal at scope teardown.

    await tester.runAsync(() async {
      await manager.enqueueTracks([_track('abc')], quality: '320');
      await _waitForDownloads(manager);
    });

    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(manager),
    );
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    // A fixed sentence, never the exception's text.
    expect(
      find.textContaining("Couldn't download this track."),
      findsOneWidget,
    );
    expect(find.textContaining('boom'), findsNothing);
    expect(find.textContaining('Exception'), findsNothing);
  });

  testWidgets('a download the server refuses for good shows the server\'s '
      'sentence', (tester) async {
    const sentence =
        "The server doesn't have permission to read this music. The "
        "server's admin needs to fix it.";
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'detail': {
              'error': 'track_file_unreadable',
              'message': sentence,
              'retryable': false,
            },
          }),
          503,
        ),
      ),
    );

    await tester.runAsync(() async {
      await manager.enqueueTracks([_track('abc')], quality: '320');
      await _waitForDownloads(manager);
    });

    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(manager),
    );
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.textContaining(sentence), findsOneWidget);
    expect(find.textContaining("Couldn't download this track."), findsNothing);
    expect(find.textContaining('track_file_unreadable'), findsNothing);
  });

  testWidgets('a refused download\'s sentence is shown whole on a narrow '
      'screen at a large text size, with the quality on its own line', (
    tester,
  ) async {
    const sentence =
        "The server doesn't have permission to read this music. The "
        "server's admin needs to fix it.";
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'detail': {
              'error': 'track_file_unreadable',
              'message': sentence,
              'retryable': false,
            },
          }),
          503,
        ),
      ),
    );

    await tester.runAsync(() async {
      await manager.enqueueTracks([_track('abc')], quality: '320');
      await _waitForDownloads(manager);
    });

    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(manager),
      surface: const Size(320, 640),
    );

    final sentenceFinder = find.text(sentence);
    expect(sentenceFinder, findsOneWidget);
    expect(tester.widget<Text>(sentenceFinder).maxLines, isNull);
    final paragraph = tester.renderObject<RenderParagraph>(sentenceFinder);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(find.text('Quality: 320'), findsOneWidget);
  });

  // An internal ID is never shown to a person.
  testWidgets('a download without a title reads "Unknown track", never its '
      'ID', (tester) async {
    const id = '3f2c9a00-0000-4000-8000-000000000001';
    await _insertTrack(db, id);
    final offlineManager = DownloadManager(
      apiClient: api,
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      isOfflineFn: () => true, // the job stays queued, observable
    );
    addTearDown(offlineManager.dispose);
    await tester.runAsync(
      () => offlineManager.enqueueTracks([
        _track(id, untitled: true),
      ], quality: '320'),
    );
    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(offlineManager),
    );
    await tester.pump();
    expect(find.text('Unknown track'), findsOneWidget);
    expect(find.textContaining(id), findsNothing);
  });

  // A download in progress has the same Cancel control as a queued one,
  // through DownloadsControls.
  testWidgets('an active download has Cancel, which goes to the controller', (
    tester,
  ) async {
    await _insertTrack(db, 'act');
    // Both completers are made in the real zone (inside runAsync): the
    // client's handler runs there, and a completer made in the test's own
    // zone would deliver its value on a queue nothing drains while runAsync
    // waits.
    late final Completer<http.Response> answer;
    late final Completer<void> requestEntered;
    final manager = buildManager(
      client: MockClient((_) {
        if (!requestEntered.isCompleted) requestEntered.complete();
        return answer.future;
      }),
    );
    addTearDown(manager.dispose);
    await tester.runAsync(() async {
      answer = Completer<http.Response>();
      requestEntered = Completer<void>();
      await manager.enqueueTracks([_track('act')], quality: '320');
      await requestEntered.future;
    });
    // Runs before the dispose above: the request in flight is answered, so
    // the manager has no download left to wait for.
    addTearDown(() => answer.complete(http.Response.bytes([1], 200)));
    expect(manager.snapshot().single.isActive, isTrue);
    final controls = FakeDownloadsControls();
    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(manager, controls: controls),
    );
    await tester.pump();
    expect(find.text('Active'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel'));
    expect(controls.calls, ['cancelActive act']);
  });

  testWidgets('Clear and Cancel go through DownloadsControls (SC-26)', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    await _insertTrack(db, 'q1');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
    );
    await tester.runAsync(() async {
      await manager.enqueueTracks([_track('abc')], quality: '320');
      await _waitForDownloads(manager);
    });
    final offlineManager = DownloadManager(
      apiClient: api,
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      isOfflineFn: () => true,
    );
    addTearDown(offlineManager.dispose);
    await tester.runAsync(
      () => offlineManager.enqueueTracks([_track('q1')], quality: '320'),
    );
    final controls = FakeDownloadsControls();
    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(manager, controls: controls),
    );
    await tester.tap(find.text('Clear'));
    await pumpApp(
      tester,
      const DownloadingPage(),
      overrides: overridesFor(offlineManager, controls: controls),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    expect(controls.calls, ['clearFinished', 'cancel q1']);
  });
}

/// Listen for settled job state; no sleep/poll loop and a bounded failure.
Future<void> _waitForDownloads(DownloadManager manager) async {
  final done = Completer<void>();
  void changed() {
    if (!manager.snapshot().any((j) => j.isQueued || j.isActive) &&
        !done.isCompleted) {
      done.complete();
    }
  }

  manager.addListener(changed);
  try {
    changed(); // Completion may have preceded listener registration.
    await done.future.timeout(const Duration(seconds: 5));
  } finally {
    manager.removeListener(changed);
  }
}
