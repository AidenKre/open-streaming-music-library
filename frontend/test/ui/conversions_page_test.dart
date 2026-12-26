import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/jobs_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/conversion/conversion_service.dart';
import 'package:frontend/services/conversion/dismissed_conversion_failures.dart';
import 'package:frontend/ui/conversion_controller.dart';
import 'package:frontend/ui/conversions_page.dart';

import '../helpers/pump_app.dart';
import '../helpers/stub_track_sync.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';
import 'fake_conversion_controls.dart';

class _FixedConversionJobs extends ConversionJobsNotifier {
  _FixedConversionJobs(
    this._jobs, {
    this.enqueueError,
    this.realDismiss = false,
  });
  final List<ConversionJob> _jobs;
  final Exception? enqueueError;

  /// Dismiss through the notifier's own rule and its store.
  final bool realDismiss;
  int cancelCalls = 0;
  final List<Map<String, dynamic>> enqueueCalls = [];

  @override
  List<ConversionJob> build() => _jobs;

  void setJobs(List<ConversionJob> jobs) => state = jobs;

  @override
  Future<void> cancel(int jobId) async {
    cancelCalls++;
  }

  @override
  Future<void> refreshAll() async {}

  @override
  Future<void> dismiss(int jobId) async {
    if (realDismiss) return super.dismiss(jobId);
    state = [
      for (final j in state)
        if (j.jobId != jobId) j,
    ];
  }

  @override
  Future<ConversionJob> enqueue({
    required String uuidId,
    required String targetCodec,
    required int? targetBitrateKbps,
    required int? baseRevision,
  }) async {
    enqueueCalls.add({
      'uuidId': uuidId,
      'targetCodec': targetCodec,
      'targetBitrateKbps': targetBitrateKbps,
      'baseRevision': baseRevision,
    });
    if (enqueueError != null) throw enqueueError!;
    return ConversionJob(
      jobId: 99,
      uuidId: uuidId,
      targetCodec: targetCodec,
      targetContainer: 'm4a',
      status: const ConversionQueued(),
    );
  }
}

/// Counts the reads Retry asks for.
class _CountingRefreshJobs extends _FixedConversionJobs {
  _CountingRefreshJobs() : super(const []);
  int refreshCalls = 0;

  @override
  Future<void> refreshAll() async {
    refreshCalls++;
  }
}

/// A read status fixed to [value] (the page tests that are not about the
/// read leave it loaded, as after a successful poll).
class _FixedRead extends ConversionsReadNotifier {
  _FixedRead(this.value);
  final ConversionsRead value;

  @override
  ConversionsRead build() => value;
}

/// The server's list read fails at our own API boundary while [failing] is
/// true, else answers an empty page; [calls] counts the reads.
class _FailingJobsApi implements JobsApi {
  bool failing = true;
  int calls = 0;

  @override
  Future<JobsPage> getJobsPage({
    String? uuidId,
    String? status,
    int? cursor,
    int limit = 50,
    bool retry = true,
  }) async {
    calls++;
    if (failing) throw StateError('the list could not be read');
    return const JobsPage(jobs: []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The dismissed failures kept in memory.
class _MemoryDismissed implements DismissedConversionFailures {
  final List<int> added = [];

  @override
  Future<Set<int>> read() async => {...added};

  @override
  Future<void> add(int jobId) async => added.add(jobId);
}

/// Fresh-sync stub; [gate] (when set) holds the sync open so a test can
/// observe the in-flight state.
class _StubSync extends TrackSyncNotifier {
  Completer<void>? gate;
  int calls = 0;

  @override
  Future<TrackSyncState> build() async => const TrackSyncState();

  @override
  Future<void> sync() async {}

  @override
  Future<SyncLine?> syncFreshForUserAction() async {
    calls++;
    await gate?.future;
    return const NoSyncLine();
  }
}

const _capabilities = AppInfo(
  entities: {
    'track': EntityInfo(actions: ['convert']),
  },
  conversion: ConversionCapabilities(
    targets: [
      ConversionTargetInfo(codec: 'aac', isLossless: false),
      ConversionTargetInfo(codec: 'mp3', isLossless: false),
      ConversionTargetInfo(codec: 'flac', isLossless: true),
    ],
    bitratePresets: [320, 256, 192, 128],
  ),
);

ConversionJob _job({
  int jobId = 1,
  String uuidId = 'abc',
  String targetCodec = 'aac',
  int? targetBitrate = 192,
  String status = 'queued',
  String? errorText,
  bool? retryable,
}) => ConversionJob.fromJson({
  'job_id': jobId,
  'uuid_id': uuidId,
  'target_codec': targetCodec,
  'target_container': 'm4a',
  'target_bitrate': targetBitrate,
  'status': status,
  'error_text': errorText,
  if (retryable != null) 'retryable': retryable,
  'created_at': 1000,
  'updated_at': 1000,
});

Future<void> _insertTrack(
  AppDatabase db,
  String uuid, {
  String title = 'T',
  int revision = 1,
}) async {
  final dto = ClientTrackDto.fromJson({
    'uuid_id': uuid,
    'created_at': 1000,
    'last_updated': 1000,
    'revision': revision,
    'metadata': {
      'title': title,
      'artist': 'A',
      'codec': 'flac',
      'duration': 1.0,
      'bitrate_kbps': 1000.0,
      'sample_rate_hz': 44100,
      'channels': 2,
      'has_album_art': false,
    },
  });
  await db.into(db.tracks).insert(tracksCompanionFromDto(dto));
  await db.into(db.trackmetadata).insert(trackmetadataCompanionFromDto(dto));
}

void main() {
  late AppDatabase db;

  setUp(() {
    db = testDatabase();
  });

  // Job rows watch their track through a drift stream; unmounting the tree
  // schedules drift's stream-close timer, so every test flushes it before
  // the binding's pending-timer check.
  void testPage(String description, WidgetTesterCallback body) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        await teardownTree(tester);
      }
    });
  }

  Future<void> pumpPage(
    WidgetTester tester,
    List<ConversionJob> jobs, {
    _FixedConversionJobs? notifier,
    _StubSync? sync,
    ConversionControls? controls,
    DismissedConversionFailures? dismissed,
    ConversionsRead? read = ConversionsRead.loaded,
    bool offline = false,
    bool realJobs = false,
    _FailingJobsApi? jobsApi,
  }) {
    return pumpApp(
      tester,
      const ConversionsPage(),
      overrides: <Override>[
        ...signedInOverrides,
        if (read != null)
          conversionsReadProvider.overrideWith(() => _FixedRead(read)),
        if (realJobs)
          jobsApiProvider.overrideWithValue(jobsApi ?? _FailingJobsApi()),
        if (dismissed != null)
          dismissedConversionFailuresProvider.overrideWithValue(dismissed),
        if (controls != null)
          conversionControlsProvider.overrideWithValue(controls),
        databaseProvider.overrideWithValue(db),
        currentTrackProvider.overrideWithValue(null),
        if (!realJobs)
          conversionJobsProvider.overrideWith(
            () => notifier ?? _FixedConversionJobs(jobs),
          ),
        trackSyncProvider.overrideWith(() => sync ?? StubTrackSync()),
        appInfoProvider.overrideWith((ref) async => _capabilities),
        offlineModeProvider.overrideWith(() => TestOffline(offline)),
      ],
    );
  }

  testPage('shows an empty state with no jobs', (tester) async {
    await pumpPage(tester, const []);
    await tester.pumpAndSettle();

    expect(find.text('No conversions running or waiting.'), findsOneWidget);
  });

  testPage('offline with no jobs says it needs a connection, not "No '
      'conversions running or waiting."', (tester) async {
    await pumpPage(tester, const [], offline: true, read: null);
    await tester.pumpAndSettle();

    expect(find.text('No conversions running or waiting.'), findsNothing);
    expect(find.text('Conversions need a connection.'), findsOneWidget);
  });

  testPage('a read that failed says so and offers Retry, which reads again', (
    tester,
  ) async {
    final api = _FailingJobsApi();
    await pumpPage(tester, const [], read: null, realJobs: true, jobsApi: api);
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversionsPage)),
    );
    await container.read(conversionJobsProvider.notifier).refreshAll();
    await tester.pump();

    expect(find.text('No conversions running or waiting.'), findsNothing);
    expect(find.text("Couldn't load your conversions."), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    api.failing = false;
    final before = api.calls;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('No conversions running or waiting.'), findsOneWidget);
    expect(find.text("Couldn't load your conversions."), findsNothing);
    expect(api.calls, before + 2);
  });

  testPage('Retry on a failed read goes through the real controller to one '
      'refreshAll', (tester) async {
    final jobs = _CountingRefreshJobs();
    await pumpPage(
      tester,
      const [],
      notifier: jobs,
      read: ConversionsRead.failed,
    );
    await tester.pump();

    await tester.tap(find.text('Retry'));
    await tester.pump();

    expect(jobs.refreshCalls, 1);
  });

  testPage('before the first read finishes it shows a progress indicator, '
      'not "No conversions running or waiting."', (tester) async {
    await pumpPage(tester, const [], read: ConversionsRead.unknown);
    await tester.pump();

    expect(find.text('No conversions running or waiting.'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testPage('shows Active and Finished sections', (tester) async {
    await _insertTrack(db, 'abc');
    await _insertTrack(db, 'def');
    await pumpPage(tester, [
      _job(jobId: 1, uuidId: 'abc', status: 'running'),
      _job(jobId: 2, uuidId: 'def', status: 'done'),
    ]);
    // Not pumpAndSettle: a running job's indeterminate progress indicator
    // animates forever, so settling never completes.
    await tester.pump();
    await tester.pump();

    expect(find.text('Active'), findsOneWidget);
    expect(find.text('Finished'), findsOneWidget);
  });

  // A finished job says what it did; a track not on this device is
  // "Unknown track", never its internal ID.
  testPage('a finished job reads "Converted to …"; an active one keeps '
      '"Convert to …"', (tester) async {
    await _insertTrack(db, 'abc', title: 'Done song');
    await _insertTrack(db, 'def', title: 'Queued song');
    await pumpPage(tester, [
      _job(
        jobId: 1,
        uuidId: 'abc',
        targetCodec: 'flac',
        targetBitrate: null,
        status: 'done',
      ),
      _job(jobId: 2, uuidId: 'def', status: 'queued'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Converted to FLAC'), findsOneWidget);
    expect(find.text('Convert to AAC • 192 kbps'), findsOneWidget);
    expect(find.text('Convert to FLAC'), findsNothing);
  });

  // A cancelled job does not read as if it will run.
  testPage('a cancelled job reads "Cancelled", never "Convert to …"', (
    tester,
  ) async {
    await _insertTrack(db, 'abc', title: 'Cancelled song');
    await pumpPage(tester, [_job(uuidId: 'abc', status: 'cancelled')]);
    await tester.pumpAndSettle();
    expect(find.text('Cancelled'), findsOneWidget);
    expect(find.textContaining('Convert to'), findsNothing);
  });

  testPage('a track not on this device reads "Unknown track", never its ID', (
    tester,
  ) async {
    const id = '3f2c9a00-0000-4000-8000-000000000001';
    await pumpPage(tester, [_job(uuidId: id, status: 'queued')]);
    await tester.pumpAndSettle();
    expect(find.text('Unknown track'), findsOneWidget);
    expect(find.textContaining(id), findsNothing);
  });

  testPage(
    'a track whose title is empty reads "Unknown track", not a blank row',
    (tester) async {
      await _insertTrack(db, 'abc', title: '');
      await _insertTrack(db, 'def', title: 'Named');
      await pumpPage(tester, [
        _job(jobId: 1, uuidId: 'abc', status: 'queued'),
        _job(jobId: 2, uuidId: 'def', status: 'queued'),
      ]);
      await tester.pumpAndSettle();
      // "Named" shows that the tracks were read; only the empty title falls
      // back to the words.
      expect(find.text('Named'), findsOneWidget);
      expect(find.text('Unknown track'), findsOneWidget);
    },
  );

  testPage('queued job shows a cancel button that calls cancel', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    final notifier = _FixedConversionJobs([_job(status: 'queued')]);
    await pumpPage(tester, [], notifier: notifier);
    await tester.pumpAndSettle();

    final cancelButton = find.byTooltip('Cancel');
    expect(cancelButton, findsOneWidget);
    await tester.tap(cancelButton);
    await tester.pumpAndSettle();

    expect(notifier.cancelCalls, 1);
  });

  // The page's inputs go to the ConversionControls controller.
  testPage('Cancel is the controller\'s; its failure is shown', (tester) async {
    await _insertTrack(db, 'abc');
    final controls = FakeConversionControls(
      cancelError: "Couldn't cancel the conversion. Try again.",
    );
    await pumpPage(tester, [
      _job(jobId: 7, status: 'queued'),
    ], controls: controls);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(controls.calls, ['cancel 7']);
    expect(
      find.text("Couldn't cancel the conversion. Try again."),
      findsOneWidget,
    );
  });

  testPage('Retry starts the controller\'s flow with the failed job\'s '
      'target', (tester) async {
    await _insertTrack(db, 'abc');
    final controls = FakeConversionControls(
      prep: const ConversionRefused('Nope.'),
    );
    await pumpPage(tester, [
      _job(
        jobId: 3,
        status: 'failed',
        targetCodec: 'aac',
        targetBitrate: 192,
        errorText: 'boom',
      ),
    ], controls: controls);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(controls.calls, ['begin abc aac 192', 'end abc']);
    expect(find.text('Nope.'), findsOneWidget);
  });

  testPage('a failed job offers Dismiss, which asks the controls to dismiss '
      'it', (tester) async {
    await _insertTrack(db, 'abc');
    await _insertTrack(db, 'def');
    final controls = FakeConversionControls();
    await pumpPage(tester, [
      _job(jobId: 1, uuidId: 'abc', status: 'failed', errorText: 'boom'),
      _job(jobId: 2, uuidId: 'def', status: 'queued'),
    ], controls: controls);
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('Dismiss'),
      findsOneWidget,
      reason: 'the queued job shows no Dismiss',
    );
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();
    expect(controls.calls, contains('dismiss 1'));
  });

  testPage('running job shows an indeterminate progress indicator', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [_job(status: 'running')]);
    await tester.pump();
    await tester.pump();

    final indicator = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(indicator.value, isNull);
  });

  testPage('running job also shows a cancel button', (tester) async {
    await _insertTrack(db, 'abc');
    final notifier = _FixedConversionJobs([_job(status: 'running')]);
    await pumpPage(tester, [], notifier: notifier);
    await tester.pump();
    await tester.pump();

    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    expect(notifier.cancelCalls, 1);
  });

  testPage('done job shows a check icon, no cancel button', (tester) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [_job(status: 'done')]);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.byTooltip('Cancel'), findsNothing);
  });

  testPage('failed job shows its error text and an error-icon Retry', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [
      _job(
        status: 'failed',
        errorText:
            'track changed since the conversion '
            'was requested',
      ),
    ]);
    await tester.pumpAndSettle();

    expect(
      find.text('track changed since the conversion was requested'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.byTooltip('Retry'), findsOneWidget);
  });

  testPage('a failure a retry cannot fix shows the error icon and no Retry, '
      'but keeps Dismiss', (tester) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [
      _job(
        status: 'failed',
        errorText: 'the tool is missing',
        retryable: false,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.byTooltip('Retry'), findsNothing);
    expect(find.byTooltip('Dismiss'), findsOneWidget);
  });

  testPage('a failure whose retryable flag is true, or unknown, offers Retry', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    await _insertTrack(db, 'def');
    await pumpPage(tester, [
      _job(
        jobId: 1,
        uuidId: 'abc',
        status: 'failed',
        errorText: 'a',
        retryable: true,
      ),
      _job(jobId: 2, uuidId: 'def', status: 'failed', errorText: 'b'),
    ]);
    await tester.pumpAndSettle();

    expect(find.byTooltip('Retry'), findsNWidgets(2));
  });

  testPage('a failed job shows the server\'s sentence as it is, with no '
      'prefix', (tester) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [
      _job(
        status: 'failed',
        errorText: 'The conversion failed. The original was kept.',
      ),
    ]);
    await tester.pumpAndSettle();

    expect(
      find.text('The conversion failed. The original was kept.'),
      findsOneWidget,
    );
    expect(find.textContaining('Failed:'), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });

  testPage('a failed job with an empty text shows the page\'s own sentence', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [_job(status: 'failed', errorText: '  ')]);
    await tester.pumpAndSettle();

    expect(find.text('The conversion failed.'), findsOneWidget);
  });

  testPage('a failed job without any text shows the page\'s own sentence', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [_job(status: 'failed', errorText: null)]);
    await tester.pumpAndSettle();

    expect(find.text('The conversion failed.'), findsOneWidget);
    expect(find.text('Conversion failed'), findsNothing);
  });

  testPage('Retry opens the confirm sheet preselected, then posts the '
      'same target at the fresh revision', (tester) async {
    await _insertTrack(db, 'abc', revision: 5);
    final notifier = _FixedConversionJobs([
      _job(
        status: 'failed',
        targetCodec: 'mp3',
        targetBitrate: 256,
        errorText: 'boom',
      ),
    ]);
    // Retry waits for a fresh sync that ends well, as that of the stub does.
    await pumpPage(tester, [], notifier: notifier, sync: _StubSync());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();

    // No target picker: straight to the irreversible confirm.
    expect(find.text('Convert to'), findsNothing);
    expect(find.text('Convert to MP3 at 256kbps?'), findsOneWidget);
    expect(notifier.enqueueCalls, isEmpty, reason: 'nothing before confirm');

    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Convert'));
    await tester.pumpAndSettle();

    expect(notifier.enqueueCalls, [
      {
        'uuidId': 'abc',
        'targetCodec': 'mp3',
        'targetBitrateKbps': 256,
        'baseRevision': 5,
      },
    ]);
  });

  testPage('an accepted Retry dismisses the failure it came from', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    final dismissed = _MemoryDismissed();
    final notifier = _FixedConversionJobs([
      _job(jobId: 4, status: 'failed', errorText: 'boom'),
    ], realDismiss: true);
    await pumpPage(
      tester,
      [],
      notifier: notifier,
      dismissed: dismissed,
      sync: _StubSync(),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Convert'));
    await tester.pumpAndSettle();

    expect(notifier.enqueueCalls, hasLength(1));
    expect(dismissed.added, [4]);
    expect(find.text('boom'), findsNothing);
    expect(find.byTooltip('Retry'), findsNothing);
  });

  testPage('a Retry the server refuses dismisses nothing', (tester) async {
    await _insertTrack(db, 'abc');
    final dismissed = _MemoryDismissed();
    final notifier = _FixedConversionJobs(
      [_job(jobId: 4, status: 'failed', errorText: 'boom')],
      enqueueError: ApiException(507, jsonEncode({'detail': 'disk full'})),
      realDismiss: true,
    );
    await pumpPage(
      tester,
      [],
      notifier: notifier,
      dismissed: dismissed,
      sync: _StubSync(),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Convert'));
    await tester.pumpAndSettle();

    expect(notifier.enqueueCalls, hasLength(1));
    expect(dismissed.added, isEmpty);
    expect(find.text('boom'), findsOneWidget);
    expect(find.byTooltip('Retry'), findsOneWidget);
  });

  testPage('Retry surfaces an enqueue error as a readable snackbar', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    final notifier = _FixedConversionJobs([
      _job(status: 'failed', errorText: 'boom'),
    ], enqueueError: ApiException(507, jsonEncode({'detail': 'disk full'})));
    // Retry waits for a fresh sync that ends well, as that of the stub does.
    await pumpPage(tester, [], notifier: notifier, sync: _StubSync());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Convert'));
    await tester.pumpAndSettle();

    expect(notifier.enqueueCalls, hasLength(1));
    expect(find.text('Not enough disk space on the server.'), findsOneWidget);
    expect(find.textContaining('ApiException'), findsNothing);
    // Re-enabled once the flow finished.
    final retry = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.error_outline),
        matching: find.byType(IconButton),
      ),
    );
    expect(retry.onPressed, isNotNull);
  });

  testPage('Retry is disabled while its flow is in flight (no double submit)', (
    tester,
  ) async {
    await _insertTrack(db, 'abc');
    final notifier = _FixedConversionJobs([
      _job(status: 'failed', errorText: 'boom'),
    ]);
    final sync = _StubSync()..gate = Completer<void>();
    await pumpPage(tester, [], notifier: notifier, sync: sync);
    await tester.pumpAndSettle();

    IconButton retryButton() => tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.error_outline),
        matching: find.byType(IconButton),
      ),
    );

    await tester.tap(find.byTooltip('Retry'));
    await tester.pump();
    expect(retryButton().onPressed, isNull);
    await tester.tap(find.byTooltip('Retry'), warnIfMissed: false);
    await tester.pump();
    expect(sync.calls, 1, reason: 'second tap did not start a second flow');

    sync.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Convert to AAC at 192kbps?'), findsOneWidget);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Convert'));
    await tester.pumpAndSettle();

    expect(notifier.enqueueCalls, hasLength(1));
  });

  testPage('cancelled job shows a cancelled icon, no action', (tester) async {
    await _insertTrack(db, 'abc');
    await pumpPage(tester, [_job(status: 'cancelled')]);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
  });

  testPage('shows the track title resolved from the local database', (
    tester,
  ) async {
    await _insertTrack(db, 'abc', title: 'My Favorite Song');
    await pumpPage(tester, [_job(uuidId: 'abc', status: 'done')]);
    await tester.pumpAndSettle();

    expect(find.text('My Favorite Song'), findsOneWidget);
  });

  testPage('a not-yet-synced track\'s title appears once a pull lands it', (
    tester,
  ) async {
    await pumpPage(tester, [_job(uuidId: 'later', status: 'done')]);
    await tester.pumpAndSettle();
    // "Unknown track" until synced, never the ID.
    expect(find.text('Unknown track'), findsOneWidget);
    expect(find.text('later'), findsNothing);

    await _insertTrack(db, 'later', title: 'Arrived Later');
    await tester.pumpAndSettle();
    expect(find.text('Arrived Later'), findsOneWidget);
    expect(find.text('Unknown track'), findsNothing);

    // A later rename (another /changes upsert) is reflected too.
    await (db.update(db.trackmetadata)..where((t) => t.uuidId.equals('later')))
        .write(const TrackmetadataCompanion(title: Value('Renamed')));
    await tester.pumpAndSettle();
    expect(find.text('Renamed'), findsOneWidget);
  });

  testPage(
    'Retry keeps its flow when its row is scrolled away (unmounted) during '
    'the sync',
    (tester) async {
      await _insertTrack(db, 'abc', revision: 3);
      final notifier = _FixedConversionJobs([
        _job(jobId: 1, status: 'failed', errorText: 'boom'),
        for (var i = 2; i < 40; i++)
          _job(jobId: i, uuidId: 'other$i', status: 'done'),
      ]);
      final sync = _StubSync()..gate = Completer<void>();
      await pumpPage(tester, [], notifier: notifier, sync: sync);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Retry'));
      await tester.pump();
      expect(sync.calls, 1);

      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(
        find.byTooltip('Retry', skipOffstage: false),
        findsNothing,
        reason: 'the failed row (and its state) is disposed',
      );

      sync.gate!.complete();
      await tester.pumpAndSettle();
      expect(
        find.text('Convert to AAC at 192kbps?'),
        findsOneWidget,
        reason: 'the flow continued on the page context',
      );
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Convert'));
      await tester.pumpAndSettle();

      expect(notifier.enqueueCalls, [
        {
          'uuidId': 'abc',
          'targetCodec': 'aac',
          'targetBitrateKbps': 192,
          'baseRevision': 3,
        },
      ]);
    },
  );

  testPage('a row\'s in-flight Retry state stays with its job when the list '
      'reorders', (tester) async {
    await _insertTrack(db, 'abc');
    await _insertTrack(db, 'def');
    final jobA = _job(
      jobId: 1,
      uuidId: 'abc',
      status: 'failed',
      errorText: 'a',
    );
    final notifier = _FixedConversionJobs([jobA]);
    final sync = _StubSync()..gate = Completer<void>();
    await pumpPage(tester, [], notifier: notifier, sync: sync);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Retry'));
    await tester.pump();

    // A newer failed job for another track lands ABOVE job A.
    final jobB = _job(
      jobId: 2,
      uuidId: 'def',
      status: 'failed',
      errorText: 'b',
    );
    notifier.setJobs([jobB, jobA]);
    await tester.pump();

    IconButton retryFor(String error) => tester.widget<IconButton>(
      find.descendant(
        of: find.ancestor(
          of: find.text(error),
          matching: find.byType(ListTile),
        ),
        matching: find.widgetWithIcon(IconButton, Icons.error_outline),
      ),
    );
    expect(retryFor('a').onPressed, isNull, reason: 'A is still retrying');
    expect(
      retryFor('b').onPressed,
      isNotNull,
      reason: "B must not inherit A's in-flight flag",
    );

    sync.gate!.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(retryFor('a').onPressed, isNotNull);
  });
}
