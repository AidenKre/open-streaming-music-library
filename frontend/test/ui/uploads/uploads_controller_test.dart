// The Uploads page controller forwards each input to the model (upload
// manager, picker, ZIP children projection, visibility seam) and holds
// only presentation state. Leaving the page (dispose) stops polling but
// never cancels or quiesces a transfer.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart' show NetworkException;
import 'package:frontend/models/dto/upload_dtos.dart'
    show UploadItemPage, UploadUsage;
import 'package:frontend/models/feature_blocks.dart' show SizeLimitBytes;
import 'package:frontend/providers/providers.dart'
    show sharedPreferencesProvider;
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show UploadIntentRecord;
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_run_store.dart' as store;
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:frontend/services/uploads/upload_status_text.dart'
    show retryFailedImportsText, uploadActionFailedText;
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:frontend/ui/uploads/uploads_controller.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_uploads_api.dart'
    show FakeUploadsApi, apiError, itemJson;
import '../fake_uploads_controls.dart' show FakeUploadManager;

/// The usage provider without the route: counts the reads asked of it.
class _FakeUsage extends UploadUsageNotifier {
  int refreshes = 0;

  @override
  UploadUsage? build() => null;

  @override
  Future<void> refresh() async => refreshes++;

  void emit(UploadUsage? usage) => state = usage;
}

/// The settings without the backend sync; the setter is the real one and
/// writes the stored preferences.
class _Settings extends SettingsNotifier {
  @override
  Future<AppSettings> build() async => const AppSettings(
    persistedStreamQuality: 'original',
    downloadQuality: 'original',
    notifyStaleDownloads: true,
  );
}

class _FakePicker implements UploadSourcePicker {
  final queue = <UploadSelection>[];
  int picks = 0;
  Object? error;
  Completer<void>? gate;
  int pickOnes = 0;
  @override
  Future<UploadSelection> pick() async {
    picks++;
    await gate?.future;
    if (error != null) Error.throwWithStackTrace(error!, StackTrace.current);
    return queue.isEmpty
        ? const UploadSelection(sources: [], unavailable: [])
        : queue.removeAt(0);
  }

  /// The single-file panel; it answers from the same queue and counts as a
  /// pick, and [pickOnes] counts it apart.
  @override
  Future<UploadSelection> pickOne() {
    pickOnes++;
    return pick();
  }

  final folders = <String?>[];
  int folderPicks = 0;
  @override
  Future<String?> pickFolder() async {
    folderPicks++;
    return folders.isEmpty ? null : folders.removeAt(0);
  }
}

class _FakeChildren implements UploadZipChildren {
  final requests = <String>[];
  Completer<ZipChildren> answer = Completer();
  void Function(ZipChildren snapshot)? onRefreshed;
  final closed = <String>[];
  @override
  Future<ZipChildren> open(
    String batchUuid,
    String parentItemUuid, {
    void Function(ZipChildren snapshot)? onRefreshed,
  }) {
    requests.add('$batchUuid/$parentItemUuid');
    this.onRefreshed = onRefreshed;
    return answer.future;
  }

  @override
  Future<ZipChildren> refresh(
    String batchUuid,
    String parentItemUuid, {
    void Function(ZipChildren snapshot)? onRefreshed,
  }) => open(batchUuid, parentItemUuid, onRefreshed: onRefreshed);

  @override
  void close(String parentItemUuid) => closed.add(parentItemUuid);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _emptyOverview = UploadsOverview(
  availability: UploadsAvailability.available,
  counts: UploadCounts(
    total: 0,
    inProgress: 0,
    readyForReview: 0,
    needsAttention: 0,
    done: 0,
    cancelled: 0,
    expired: 0,
  ),
);

const _offlineOverview = UploadsOverview(
  availability: UploadsAvailability.offline,
  counts: UploadCounts(
    total: 0,
    inProgress: 0,
    readyForReview: 0,
    needsAttention: 0,
    done: 0,
    cancelled: 0,
    expired: 0,
  ),
);

const _zip = ZipChildren(
  children: [],
  valid: 2,
  failed: 1,
  checking: 0,
  cancelled: 0,
  skipped: null,
);

void main() {
  late FakeUploadManager manager;
  late _FakePicker picker;
  late _FakeChildren children;
  late NotifierUploadsVisibility visibility;
  late _FakeUsage usage;
  late StateProvider<UploadsOverview?> overviewState;
  late ProviderContainer container;
  late Directory dir;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    manager = FakeUploadManager();
    picker = _FakePicker();
    children = _FakeChildren();
    visibility = NotifierUploadsVisibility();
    usage = _FakeUsage();
    overviewState = StateProvider<UploadsOverview?>((ref) => _emptyOverview);
    container = ProviderContainer(
      overrides: [
        uploadManagerProvider.overrideWithValue(manager),
        uploadSourcePickerProvider.overrideWithValue(picker),
        uploadZipChildrenProvider.overrideWithValue(children),
        uploadsVisibilityProvider.overrideWithValue(visibility),
        uploadUsageProvider.overrideWith(() => usage),
        sharedPreferencesProvider.overrideWith((_) async => prefs),
        settingsProvider.overrideWith(_Settings.new),
        uploadsOverviewProvider.overrideWith((ref) => ref.watch(overviewState)),
      ],
    );
    dir = Directory.systemTemp.createTempSync('uploads_controller_test');
  });
  tearDown(() {
    container.dispose();
    manager.dispose();
    visibility.dispose();
    dir.deleteSync(recursive: true);
  });

  UploadsControls create() =>
      container.read(uploadsControllerFactoryProvider)();

  Future<FileUploadSource> file(String name, {int bytes = 4}) async {
    final f = File('${dir.path}/$name')
      ..writeAsBytesSync(List.filled(bytes, 1));
    return FileUploadSource.open(f.path);
  }

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  group('state and visibility', () {
    test('forwards the model overview, live', () async {
      final c = create();
      var notified = 0;
      c.addListener(() => notified++);
      expect(c.overview, same(_emptyOverview));
      container.read(overviewState.notifier).state = _offlineOverview;
      await settle();
      expect(c.overview, same(_offlineOverview));
      expect(notified, greaterThan(0));
      c.dispose();
    });

    test('page visibility drives the polling seam; leaving clears it', () {
      final c = create();
      expect(visibility.visible.value, isFalse);
      c.setPageVisible(true);
      expect(visibility.visible.value, isTrue);
      c.setPageVisible(false);
      expect(visibility.visible.value, isFalse);
      c.setPageVisible(true);
      c.dispose();
      expect(visibility.visible.value, isFalse);
    });

    test(
      'the usage line follows the usage figures, null while unknown',
      () async {
        final c = create();
        expect(c.usageText, isNull);
        usage.emit(
          const UploadUsage(
            libraryBytes: 2048,
            librarySizesUnknown: 0,
            waitingBytes: 0,
            waitingToCheck: 0,
            limit: SizeLimitBytes(1024 * 1024),
          ),
        );
        await settle();
        expect(c.usageText, usageLineText(usage.state));
        expect(c.usageText, '2.0 KB of 1.0 MB used');
        usage.emit(null);
        await settle();
        expect(c.usageText, isNull);
        c.dispose();
      },
    );

    test('Uploads opening reads the usage once; hiding does not', () {
      final c = create();
      expect(usage.refreshes, 0);
      c.setPageVisible(true);
      expect(usage.refreshes, 1);
      c.setPageVisible(false);
      expect(usage.refreshes, 1);
      c.dispose();
    });

    test('leaving the page cancels nothing and quiesces nothing', () {
      final c = create();
      c.setPageVisible(true);
      c.dispose();
      expect(manager.calls, isEmpty);
    });

    test('a disposed controller no longer follows the model', () async {
      final c = create();
      c.dispose();
      container.read(overviewState.notifier).state = _offlineOverview;
      await settle();
      expect(c.overview, same(_emptyOverview));
    });
  });

  group('Import without review, the tally lines and Try again', () {
    UploadRunSummary run(
      String id, {
      String? tally,
      int? failed,
      String? review,
      List<String> reviews = const [],
    }) => UploadRunSummary(
      store.UploadRun(
        runId: id,
        localBindingId: 'bind',
        kind: 'files',
        label: 'Run $id',
        rootPath: null,
        autoImport: false,
        state: 'done',
        filesFound: 1,
        bytesFound: null,
        filesPrepared: null,
        alreadyOnServer: null,
        leftOut: null,
        notSentLimit: null,
        createdAt: 1,
        updatedAt: 1,
      ),
      const {},
      tallyLine: tally,
      importFailed: failed,
      reviewBatchUuid: review,
      reviewBatchUuids: reviews,
    );

    UploadsOverview withLines({
      List<UploadRunSummary> runs = const [],
      List<UploadBatchSummary> others = const [],
    }) => UploadsOverview(
      availability: UploadsAvailability.available,
      counts: _emptyOverview.counts,
      runs: runs,
      otherBatches: others,
    );

    test('the switch reads the setting (off while unknown), writes it, and a '
        'change notifies the page', () async {
      final c = create();
      await settle();
      expect(c.importWithoutReview, isFalse);
      var notified = 0;
      c.addListener(() => notified++);
      await c.setImportWithoutReview(true);
      await settle();
      expect(prefs.getBool('uploads.import_without_review'), isTrue);
      expect(c.importWithoutReview, isTrue);
      expect(notified, greaterThan(0));
      await c.setImportWithoutReview(false);
      await settle();
      expect(c.importWithoutReview, isFalse);
      c.dispose();
    });

    test('the run line carries the counts its Cancel would cancel and keep, '
        'and whether it has nothing left to cancel', () async {
      final c = create();
      final counted = UploadRunSummary(
        store.UploadRun(
          runId: 'r1',
          localBindingId: 'bind',
          kind: 'files',
          label: 'Run r1',
          rootPath: null,
          autoImport: false,
          state: 'preparing',
          filesFound: 10,
          bytesFound: null,
          filesPrepared: 6,
          alreadyOnServer: null,
          leftOut: null,
          notSentLimit: null,
          createdAt: 1,
          updatedAt: 1,
        ),
        const {},
        tallyNeedBytes: 2,
        tallyKept: 3,
      );
      final unknown = run('r2');
      container.read(overviewState.notifier).state = withLines(
        runs: [counted, unknown],
      );
      await settle();
      expect(c.runs.first.cancelCount, 4 + 2);
      expect(c.runs.first.keptCount, 3);
      expect(c.runs.first.nothingLeftToCancel, isFalse);
      expect(c.runs.last.cancelCount, isNull);
      expect(c.runs.last.keptCount, isNull);
      expect(c.runs.last.nothingLeftToCancel, isTrue);
      c.dispose();
    });

    test('the run and batch lines come from the model values', () async {
      final c = create();
      container.read(overviewState.notifier).state = withLines(
        runs: [
          run('r1', tally: '1 file · 1 imported', failed: 5, review: 'b1'),
        ],
        others: const [
          UploadBatchSummary(
            batchUuid: 'o1',
            title: 'Other upload',
            tallyLine: '3 files',
            importFailed: null,
            reviewBatchUuid: 'o1',
          ),
        ],
      );
      await settle();
      final r = c.runs.single;
      expect(r.tally, '1 file · 1 imported');
      expect(r.importFailed, 5);
      expect(r.reviewBatchUuid, 'b1');
      final b = c.otherBatches.single;
      expect(b.batchUuid, 'o1');
      expect(b.title, 'Other upload');
      expect(b.tally, '3 files');
      expect(b.importFailed, isNull);
      expect(b.reviewBatchUuid, 'o1');
      c.dispose();
    });

    test('a run line carries every batch to review, oldest first', () async {
      final c = create();
      container.read(overviewState.notifier).state = withLines(
        runs: [
          run('r1', review: 'b1', reviews: ['b1', 'b2']),
        ],
      );
      await settle();
      expect(c.runs.single.reviewBatchUuids, ['b1', 'b2']);
      c.dispose();
    });

    test('the two waiting lines follow the usage figures', () async {
      final c = create();
      expect(c.waitingToCheckLine, isNull);
      expect(c.serverBusyLine, isNull);
      usage.emit(
        const UploadUsage(
          libraryBytes: 0,
          librarySizesUnknown: 0,
          waitingBytes: 0,
          waitingToCheck: 480,
          limit: SizeLimitBytes(1024),
          backgroundPaused: true,
        ),
      );
      await settle();
      expect(c.waitingToCheckLine, '480 files waiting to be checked');
      expect(
        c.serverBusyLine,
        'The server is busy. Checking is slower until it is quieter.',
      );
      usage.emit(null);
      await settle();
      expect(c.waitingToCheckLine, isNull);
      expect(c.serverBusyLine, isNull);
      c.dispose();
    });

    test('Try again forwards the run or batch and the notice says how many '
        'were sent', () async {
      final c = create();
      manager.retrySends = 5;
      await c.retryFailedImports(runId: 'r1');
      expect(manager.calls, ['retryFailedImports r1']);
      expect(c.notice!.title, retryFailedImportsText(5));
      manager.retrySends = 0;
      await c.retryFailedImports(batchUuid: 'o1');
      expect(manager.calls.last, 'retryFailedImports o1');
      expect(c.notice!.title, retryFailedImportsText(0));
      c.dispose();
    });

    test('Try again\'s notice also says how many files with edits were kept '
        'for review', () async {
      final c = create();
      manager.retrySends = 2;
      manager.retryKept = 1;
      await c.retryFailedImports(runId: 'r1');
      expect(c.notice!.title, retryFailedImportsText(2, kept: 1));
      c.dispose();
    });

    test('a second tap while Try again runs does nothing', () async {
      final c = create();
      manager.retryGate = Completer<void>();
      final first = c.retryFailedImports(runId: 'r1');
      await c.retryFailedImports(runId: 'r1');
      expect(manager.calls, ['retryFailedImports r1']);
      manager.retryGate!.complete();
      await first;
      c.dispose();
    });

    test(
      'Try again on a second run works while the first one is being sent',
      () async {
        final c = create();
        manager.retryGate = Completer<void>();
        final first = c.retryFailedImports(runId: 'a');
        final second = c.retryFailedImports(runId: 'b');
        expect(manager.calls, ['retryFailedImports a', 'retryFailedImports b']);
        expect(c.retryingImports(runId: 'a'), isTrue);
        expect(c.retryingImports(runId: 'b'), isTrue);
        expect(c.retryingImports(batchUuid: 'a'), isFalse);
        manager.retryGate!.complete();
        await first;
        await second;
        expect(c.retryingImports(runId: 'a'), isFalse);
        expect(c.retryingImports(runId: 'b'), isFalse);
        c.dispose();
      },
    );

    test('a failed Try again is the page notice, never thrown', () async {
      final c = create();
      manager.retryError = StateError('boom');
      await c.retryFailedImports(runId: 'r1');
      expect(c.notice!.title, uploadActionFailedText);
      c.dispose();
    });
  });

  group('a failed action reads as the review page reads it', () {
    test('Try again without a connection: "Can\'t reach your server right '
        'now."', () async {
      final c = create();
      manager.retryError = NetworkException('down', attemptsMade: 1);
      await c.retryFailedImports(runId: 'r1');
      expect(c.notice!.title, "Can't reach your server right now.");
      c.dispose();
    });
  });

  group('row actions', () {
    test('cancel forwards to the manager', () async {
      final c = create();
      await c.cancel('i-1');
      expect(manager.calls, ['cancel i-1']);
      c.dispose();
    });

    test('cancelling a run forwards to the manager', () async {
      final c = create();
      await c.cancelRun('run-1');
      expect(manager.calls, ['cancelRun run-1']);
      c.dispose();
    });

    test('opening the Cancel box asks the manager for a poll once', () async {
      final c = create();
      c.refreshForCancelBox();
      expect(manager.calls, ['pollNow']);
      c.dispose();
    });

    test('a failed run cancel is reported like an item cancel', () async {
      final c = create();
      manager.cancelError = StateError('no');
      await c.cancelRun('run-1');
      expect(c.notice?.title, 'Something went wrong. Try again.');
      c.dispose();
    });

    test('reselect picks a file and offers it for the item', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('again.flac')], unavailable: []),
      );
      await c.reselect('i-1');
      expect(manager.calls, ['reselect i-1 again.flac']);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('reselect opens the single-file panel', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('again.flac')], unavailable: []),
      );
      await c.reselect('i-1');
      expect(picker.pickOnes, 1);
      c.dispose();
    });

    test('a different file on reselect is explained', () async {
      final c = create();
      manager.reselectOutcome = ReselectOutcome.differentFile;
      picker.queue.add(
        UploadSelection(sources: [await file('other.flac')], unavailable: []),
      );
      await c.reselect('i-1');
      expect(
        c.notice?.title,
        "That's a different file. Pick the same file that was added.",
      );
      c.dismissNotice();
      expect(c.notice, isNull);
      c.dispose();
    });

    test('a cancelled reselect pick does nothing', () async {
      final c = create();
      await c.reselect('i-1');
      expect(picker.picks, 1);
      expect(manager.calls, isEmpty);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('a reselect pick that cannot be opened is explained', () async {
      final c = create();
      picker.queue.add(
        const UploadSelection(sources: [], unavailable: ['gone.flac']),
      );
      await c.reselect('i-1');
      expect(manager.calls, isEmpty);
      expect(c.notice?.title, "That file couldn't be read.");
      c.dispose();
    });
  });

  group('runs and progress', () {
    UploadRunSummary run(
      String id,
      String state, {
      int? found,
      int? prepared,
      int? notSent,
      Map<String, int> byState = const {},
    }) => UploadRunSummary(
      store.UploadRun(
        runId: id,
        localBindingId: 'bind',
        kind: 'folder',
        label: 'Run $id',
        rootPath: '/Users/x/$id',
        autoImport: false,
        state: state,
        filesFound: found,
        bytesFound: null,
        filesPrepared: prepared,
        alreadyOnServer: null,
        leftOut: null,
        notSentLimit: notSent,
        createdAt: 1,
        updatedAt: 1,
      ),
      byState,
    );

    UploadsOverview withRuns(
      List<UploadRunSummary> runs, {
      UploadsAvailability availability = UploadsAvailability.available,
    }) => UploadsOverview(
      availability: availability,
      counts: _emptyOverview.counts,
      runs: runs,
    );

    test('each run carries its label, its line and whether Cancel is '
        'offered', () async {
      final c = create();
      container.read(overviewState.notifier).state = withRuns([
        run('prep', 'preparing', found: 12000, prepared: 3),
        run('send', 'sending', byState: const {'transferring': 1}),
        run('need', 'needs_folder'),
        run('lim', 'stopped_at_limit', notSent: 2),
        run('done', 'done'),
        run('canc', 'cancelled'),
      ]);
      await settle();
      expect(
        [for (final r in c.runs) r.runId],
        ['prep', 'send', 'need', 'lim', 'done', 'canc'],
      );
      expect(
        [for (final r in c.runs) r.label],
        ['Run prep', 'Run send', 'Run need', 'Run lim', 'Run done', 'Run canc'],
      );
      expect(
        [for (final r in c.runs) r.line],
        [
          'Preparing 3 of 12,000',
          null,
          'Choose the folder again to continue',
          'Not uploaded, over your storage limit: 2 files',
          null,
          null,
        ],
      );
      expect(
        [for (final r in c.runs) r.offersCancel],
        [true, true, true, false, false, false],
      );
      expect(
        [for (final r in c.runs) r.offersFolderPick],
        [false, false, true, false, false, false],
      );
      c.dispose();
    });

    test('a run in progress without a connection reads Paused', () async {
      final c = create();
      container.read(overviewState.notifier).state = withRuns([
        run('prep', 'preparing', found: 2, prepared: 1),
        run('send', 'sending', byState: const {'transferring': 1}),
      ], availability: UploadsAvailability.offline);
      await settle();
      expect(
        [for (final r in c.runs) r.line],
        [
          'Paused: not connected to the server',
          'Paused: not connected to the server',
        ],
      );
      c.dispose();
    });

    test('a run in progress reads only Paused when the server stops offering '
        'uploads: the server did answer', () async {
      final c = create();
      container.read(overviewState.notifier).state = withRuns([
        run('prep', 'preparing', found: 2, prepared: 1),
        run('send', 'sending', byState: const {'transferring': 1}),
      ], availability: UploadsAvailability.notAdvertised);
      await settle();
      expect([for (final r in c.runs) r.line], ['Paused', 'Paused']);
      c.dispose();
    });

    test('a sending run whose files are all imported or held for review '
        'reads as finished: no Cancel, no Paused', () async {
      final c = create();
      container.read(overviewState.notifier).state = withRuns([
        run(
          'held',
          'sending',
          found: 45,
          byState: const {'imported': 40, 'review_ready': 5},
        ),
        run(
          'lim',
          'sending',
          found: 3,
          notSent: 1,
          byState: const {'imported': 2},
        ),
      ], availability: UploadsAvailability.offline);
      await settle();
      expect([for (final r in c.runs) r.offersCancel], [false, false]);
      expect(
        [for (final r in c.runs) r.line],
        [null, 'Not uploaded, over your storage limit: 1 file'],
      );
      c.dispose();
    });

    test('no runs until the uploads load', () {
      final c = create();
      container.read(overviewState.notifier).state = null;
      expect(c.runs, isEmpty);
      c.dispose();
    });

    test("a row's progress is the manager's listenable for that item", () {
      final c = create();
      final listenable = c.progressOf('i-1');
      expect(listenable, same(manager.itemProgress['i-1']));
      manager.itemProgress['i-1']!.value = 42;
      expect(listenable.value, 42);
      c.dispose();
    });
  });

  group('Add files', () {
    test('picked files go to the manager in pick order', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(
          sources: [await file('b.flac'), await file('a.mp3')],
          unavailable: [],
        ),
      );
      await c.addFiles();
      expect(manager.added, [
        ['b.flac', 'a.mp3'],
      ]);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('busy while picking and hashing, then not', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('a.flac')], unavailable: []),
      );
      manager.addGate = Completer();
      final done = c.addFiles();
      await settle();
      expect(c.adding, isTrue);
      manager.addGate!.complete();
      await done;
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('adding is false while the run is still being prepared, and the '
        'left-out notice appears when the preparation ends', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('a.flac')], unavailable: []),
      );
      manager
        ..storesRun = true
        ..addGate = Completer()
        ..addResult = const AddFilesResult(
          batchUuids: ['b'],
          leftOut: [LeftOutFile('a.flac', LeftOutReason.empty)],
        );
      var notified = 0;
      c.addListener(() => notified++);

      final done = c.addFiles();
      await settle();
      expect(c.adding, isFalse);
      expect(notified, greaterThanOrEqualTo(2));
      expect(c.notice, isNull);

      manager.addGate!.complete();
      await done;
      expect(c.notice?.title, '1 file was left out');
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('a second Add files while the first run is prepared stays busy '
        "until its own run exists, whatever the first's end", () async {
      final c = create();
      picker.queue
        ..add(UploadSelection(sources: [await file('a.flac')], unavailable: []))
        ..add(
          UploadSelection(sources: [await file('b.flac')], unavailable: []),
        );
      manager
        ..storesRun = true
        ..addGate = Completer();
      final first = c.addFiles();
      await settle();
      expect(c.adding, isFalse);

      // The second run is not stored yet: its pick waits.
      final pickGate = Completer<void>();
      picker.gate = pickGate;
      final second = c.addFiles();
      await settle();
      expect(c.adding, isTrue);

      manager.addGate!.complete();
      await first;
      expect(c.adding, isTrue);

      pickGate.complete();
      await second;
      expect(picker.picks, 2);
      expect(c.adding, isFalse);
      c.dispose();
    });

    test(
      'a run that is never stored leaves adding true until the add ends',
      () async {
        final c = create();
        picker.queue.add(
          UploadSelection(sources: [await file('a.flac')], unavailable: []),
        );
        manager
          ..addGate = Completer()
          ..addError = const UploadsUnavailable();
        final done = c.addFiles();
        await settle();
        expect(c.adding, isTrue);
        manager.addGate!.complete();
        await done;
        expect(c.adding, isFalse);
        expect(c.notice?.title, "Uploads aren't available right now");
        c.dispose();
      },
    );

    test('a second tap while adding does not pick again', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('a.flac')], unavailable: []),
      );
      manager.addGate = Completer();
      final first = c.addFiles();
      await settle();
      await c.addFiles();
      manager.addGate!.complete();
      await first;
      expect(picker.picks, 1);
      c.dispose();
    });

    test('a cancelled pick sends nothing', () async {
      final c = create();
      await c.addFiles();
      expect(manager.calls, isEmpty);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('left-out files are named with the reason (zero-byte rule)', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(
          sources: [await file('empty.flac', bytes: 0), await file('ok.flac')],
          unavailable: ['locked.flac'],
        ),
      );
      manager.addResult = const AddFilesResult(
        batchUuids: ['b'],
        leftOut: [LeftOutFile('empty.flac', LeftOutReason.empty)],
      );
      await c.addFiles();
      expect(c.notice?.title, '2 files were left out');
      expect(c.notice?.lines, [
        'locked.flac: The file couldn\'t be read.',
        'empty.flac: The file is empty.',
      ]);
      c.dispose();
    });

    test(
      'left-out files: 20 named, then "and N more files", as Add folder',
      () async {
        final c = create();
        picker.queue.add(
          UploadSelection(sources: [await file('a.flac')], unavailable: []),
        );
        manager.addResult = AddFilesResult(
          batchUuids: const [],
          leftOut: [
            for (var i = 0; i < 30; i++)
              LeftOutFile('f$i.flac', LeftOutReason.empty),
          ],
        );
        await c.addFiles();
        expect(c.notice?.title, '30 files were left out');
        expect(c.notice?.lines.length, 21);
        expect(c.notice?.lines[19], 'f19.flac: The file is empty.');
        expect(c.notice?.lines.last, 'and 10 more files');
        c.dispose();
      },
    );

    test('the left-out title has the thousands separator', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('a.flac')], unavailable: []),
      );
      manager.addResult = AddFilesResult(
        batchUuids: const [],
        leftOut: [
          for (var i = 0; i < 1500; i++)
            LeftOutFile('f$i.flac', LeftOutReason.empty),
        ],
      );
      await c.addFiles();
      expect(c.notice?.title, '1,500 files were left out');
      expect(c.notice?.lines.last, 'and 1,480 more files');
      c.dispose();
    });

    test('one left-out file, singular', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('big.flac')], unavailable: []),
      );
      manager.addResult = const AddFilesResult(
        batchUuids: [],
        leftOut: [LeftOutFile('big.flac', LeftOutReason.tooLarge)],
      );
      await c.addFiles();
      expect(c.notice?.title, '1 file was left out');
      expect(c.notice?.lines, [
        'big.flac: The file is larger than the server accepts.',
      ]);
      c.dispose();
    });

    test('only unopenable files: the manager is not called', () async {
      final c = create();
      picker.queue.add(
        const UploadSelection(sources: [], unavailable: ['x.flac']),
      );
      await c.addFiles();
      expect(manager.calls, isEmpty);
      expect(c.notice?.title, '1 file was left out');
      c.dispose();
    });

    test('uploads not available: explained, nothing thrown', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('a.flac')], unavailable: []),
      );
      manager.addError = const UploadsUnavailable();
      await c.addFiles();
      expect(c.notice?.title, "Uploads aren't available right now");
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('when the model says Add files is off, nothing is picked', () async {
      container.read(overviewState.notifier).state = _offlineOverview;
      final c = create();
      await c.addFiles();
      expect(picker.picks, 0);
      c.dispose();
    });
  });

  group('Add folder', () {
    FolderWalkResult walkOf(int n, {int other = 0, int archives = 0}) =>
        FolderWalkResult(
          audioFiles: [for (var i = 0; i < n; i++) File('/m/Music/$i.flac')],
          bytesFound: n * 4,
          otherFiles: other,
          archivesSkipped: archives,
        );

    Future<bool> Function(FolderWalkResult, String, bool) answer(
      bool upload, {
      List<String>? names,
      List<FolderWalkResult>? seen,
      List<bool>? notThisUploadsFolder,
    }) => (result, name, notThis) async {
      names?.add(name);
      seen?.add(result);
      notThisUploadsFolder?.add(notThis);
      return upload;
    };

    test('walks the picked folder and hands confirm the walk and the '
        "folder's name", () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(2, other: 1);
      final names = <String>[];
      final seen = <FolderWalkResult>[];

      final flags = <bool>[];

      await c.addFolder(
        confirm: answer(
          false,
          names: names,
          seen: seen,
          notThisUploadsFolder: flags,
        ),
      );

      expect(manager.walked, ['/m/Music']);
      expect(names, ['Music']);
      expect(flags, [false], reason: 'Add folder continues nothing');
      expect(seen.single, same(manager.walkResult));
      c.dispose();
    });

    test('Upload calls addFolder with the path, the walk and the setting '
        'read after confirm', () async {
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(2);

      await c.addFolder(
        confirm: (result, name, _) async {
          // The person flips the switch on the sheet, then taps Upload.
          await c.setImportWithoutReview(true);
          await settle();
          return true;
        },
      );

      final add = manager.folderAdds.single;
      expect(add.path, '/m/Music');
      expect(add.walk, same(manager.walkResult));
      expect(add.autoImport, isTrue);
      expect(c.adding, isFalse);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('Cancel calls no addFolder and writes no notice', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(2);

      await c.addFolder(confirm: answer(false));

      expect(manager.folderAdds, isEmpty);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('a cancelled folder panel walks and adds nothing', () async {
      final c = create();
      picker.folders.add(null);

      await c.addFolder(confirm: answer(true));

      expect(picker.folderPicks, 1);
      expect(manager.calls, isEmpty);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('a folder with no audio file shows no sheet and says so', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(0, other: 4);
      var asked = false;

      await c.addFolder(confirm: (_, _, _) async => asked = true);

      expect(asked, isFalse);
      expect(manager.folderAdds, isEmpty);
      expect(c.notice?.title, 'No audio files in Music.');
      expect(c.notice?.lines, isEmpty);
      c.dispose();
    });

    test(
      'a folder with no audio file and some archives says how many',
      () async {
        final c = create();
        picker.folders.add('/m/Music');
        manager.walkResult = walkOf(0, archives: 2);

        await c.addFolder(confirm: (_, _, _) async => true);
        expect(
          c.notice?.title,
          'No audio files in Music. 2 archives are not included.',
        );

        manager.walkResult = walkOf(0, archives: 1);
        picker.folders.add('/m/Music');
        await c.addFolder(confirm: (_, _, _) async => true);
        expect(
          c.notice?.title,
          'No audio files in Music. 1 archive is not included.',
        );
        c.dispose();
      },
    );

    test(
      'a root that cannot be read says so, naming the folder only',
      () async {
        final c = create();
        picker.folders.add('/m/Music');
        manager.walkError = const UploadSourceUnavailable();

        await c.addFolder(confirm: answer(true));

        expect(c.notice?.title, "The folder Music couldn't be read.");
        expect(manager.folderAdds, isEmpty);
        expect(c.adding, isFalse);
        c.dispose();
      },
    );

    test('adding is true from the pick until addFolder returns, and a '
        'second tap picks nothing', () async {
      final c = create();
      picker.folders
        ..add('/m/Music')
        ..add('/m/Other');
      manager.walkResult = walkOf(1);
      manager.addGate = Completer();

      final first = c.addFolder(confirm: answer(true));
      await settle();
      expect(c.adding, isTrue);
      await c.addFolder(confirm: answer(true));
      expect(picker.folderPicks, 1);

      manager.addGate!.complete();
      await first;
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('when the model says Add files is off, nothing is picked', () async {
      container.read(overviewState.notifier).state = _offlineOverview;
      final c = create();

      await c.addFolder(confirm: answer(true));

      expect(picker.folderPicks, 0);
      c.dispose();
    });

    test('adding is false once the folder run is stored, and the left-out '
        'notice appears when the preparation ends', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager
        ..walkResult = walkOf(2)
        ..storesRun = true
        ..addGate = Completer()
        ..addResult = const AddFilesResult(
          batchUuids: [],
          leftOut: [LeftOutFile('1.flac', LeftOutReason.empty)],
        );

      final done = c.addFolder(confirm: answer(true));
      await settle();
      expect(manager.folderAdds, hasLength(1));
      expect(c.adding, isFalse);
      expect(c.notice, isNull);

      manager.addGate!.complete();
      await done;
      expect(c.notice?.title, '1 file was left out');
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('a controller disposed while its folder run is prepared sets no '
        'notice when the preparation ends', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager
        ..walkResult = walkOf(2)
        ..storesRun = true
        ..addGate = Completer()
        ..addResult = const AddFilesResult(
          batchUuids: [],
          leftOut: [LeftOutFile('1.flac', LeftOutReason.empty)],
        );

      final done = c.addFolder(confirm: answer(true));
      await settle();
      c.dispose();
      manager.addGate!.complete();
      await done;
      expect(c.notice, isNull);
    });

    test('a controller disposed during the walk shows no sheet and makes no '
        'run', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(2);
      manager.walkGate = Completer();
      var asked = false;

      final done = c.addFolder(confirm: (_, _, _) async => asked = true);
      await settle();
      c.dispose();
      manager.walkGate!.complete();
      await done;

      expect(asked, isFalse);
      expect(manager.folderAdds, isEmpty);
    });

    test('Stop takes the folder line away and frees Add folder at once, and '
        'the stopped read that ends later changes nothing', () async {
      final c = create();
      picker.folders.addAll(['/m/Music', '/m/Other']);
      manager.walkResult = walkOf(1);
      final firstGate = manager.walkGate = Completer();
      final names = <String>[];

      final first = c.addFolder(confirm: answer(true, names: names));
      await settle();
      expect(c.folderWalk?.folderName, 'Music');
      final firstStopped = manager.walkStopped!;
      var notified = 0;
      c.addListener(() => notified++);

      c.stopFolderWalk();
      expect(c.folderWalk, isNull);
      expect(c.adding, isFalse);
      expect(notified, greaterThan(0));
      expect(firstStopped(), isTrue);

      final secondGate = manager.walkGate = Completer();
      final second = c.addFolder(confirm: answer(true, names: names));
      await settle();
      expect(c.folderWalk?.folderName, 'Other');

      firstGate.complete();
      await first;
      expect(c.folderWalk?.folderName, 'Other');
      expect(names, isEmpty);
      expect(manager.folderAdds, isEmpty);

      secondGate.complete();
      await second;
      expect(names, ['Other']);
      c.dispose();
    });

    test('a folder read shows its name and count, and Stop ends it with no '
        'sheet and no run', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(1);
      manager.walkGate = Completer();
      var asked = false;

      final done = c.addFolder(confirm: (_, _, _) async => asked = true);
      await settle();
      expect(c.folderWalk?.folderName, 'Music');
      expect(c.folderWalk?.audioFound, isNull);
      expect(manager.walkStopped!(), isFalse);

      manager.walkProgress!(0);
      expect(c.folderWalk?.audioFound, 0);

      manager.walkProgress!(7);
      expect(c.folderWalk?.audioFound, 7);

      c.stopFolderWalk();
      expect(manager.walkStopped!(), isTrue);
      manager.walkGate!.complete();
      await done;

      expect(asked, isFalse);
      expect(manager.folderAdds, isEmpty);
      expect(c.adding, isFalse);
      expect(c.folderWalk, isNull);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('a stopped folder read that then fails sets no notice', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkGate = Completer();
      manager.walkError = const UploadsUnavailable();
      var asked = false;

      final done = c.addFolder(confirm: (_, _, _) async => asked = true);
      await settle();
      expect(c.folderWalk?.folderName, 'Music');

      c.stopFolderWalk();
      manager.walkGate!.complete();
      await done;

      expect(c.notice, isNull);
      expect(c.adding, isFalse);
      expect(c.folderWalk, isNull);
      expect(asked, isFalse);
      expect(manager.folderAdds, isEmpty);
      c.dispose();
    });

    test(
      'left-out files: all named up to 20, then "and N more files"',
      () async {
        final c = create();
        picker.folders.add('/m/Music');
        manager.walkResult = walkOf(25);
        manager.addResult = AddFilesResult(
          batchUuids: const [],
          leftOut: [
            for (var i = 0; i < 25; i++)
              LeftOutFile('f$i.flac', LeftOutReason.empty),
          ],
        );

        await c.addFolder(confirm: answer(true));

        expect(c.notice?.title, '25 files were left out');
        expect(c.notice?.lines.length, 21);
        expect(c.notice?.lines.first, 'f0.flac: The file is empty.');
        expect(c.notice?.lines[19], 'f19.flac: The file is empty.');
        expect(c.notice?.lines.last, 'and 5 more files');
        c.dispose();
      },
    );

    test('20 left-out files get no "more" line', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(20);
      manager.addResult = AddFilesResult(
        batchUuids: const [],
        leftOut: [
          for (var i = 0; i < 20; i++)
            LeftOutFile('f$i.flac', LeftOutReason.empty),
        ],
      );

      await c.addFolder(confirm: answer(true));

      expect(c.notice?.lines.length, 20);
      expect(c.notice?.lines.last, isNot(startsWith('and ')));
      c.dispose();
    });

    test('uploads not available: explained, nothing thrown', () async {
      final c = create();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(1);
      manager.addError = const UploadsUnavailable();

      await c.addFolder(confirm: answer(true));

      expect(c.notice?.title, "Uploads aren't available right now");
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('the notice never shows the folder path', () async {
      final c = create();
      picker.folders.add('/m/Secret/Music');
      manager.walkResult = walkOf(0);

      await c.addFolder(confirm: answer(true));

      expect(c.notice?.title, isNot(contains('Secret')));
      expect(p.basename('/m/Secret/Music'), 'Music');
      c.dispose();
    });

    UploadsOverview withWaitingRun({
      UploadsAvailability availability = UploadsAvailability.available,
      String needState = 'needs_folder',
    }) => UploadsOverview(
      availability: availability,
      counts: _emptyOverview.counts,
      runs: [
        for (final (id, state) in [('send', 'sending'), ('need', needState)])
          UploadRunSummary(
            store.UploadRun(
              runId: id,
              localBindingId: 'bind',
              kind: 'folder',
              label: 'Music',
              rootPath: '/m/Music',
              autoImport: false,
              state: state,
              filesFound: 3,
              bytesFound: null,
              filesPrepared: 1,
              alreadyOnServer: null,
              leftOut: null,
              notSentLimit: null,
              createdAt: 1,
              updatedAt: 1,
            ),
            const {},
          ),
      ],
    );

    test('Add folder on the folder of a run waiting for it continues that '
        'run and makes no new one', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      manager.continueAnswer = true;

      await c.addFolder(confirm: answer(true));

      expect(manager.continued, [(runId: 'need', path: '/m/Music')]);
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('Choose folder offers the picked path to its run, and a different '
        'folder goes on as Add folder', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Other');
      manager.walkResult = walkOf(2);
      final names = <String>[];
      final flags = <bool>[];

      await c.chooseFolderAgain(
        'need',
        confirm: answer(true, names: names, notThisUploadsFolder: flags),
      );

      expect(manager.continued, [(runId: 'need', path: '/m/Other')]);
      expect(manager.walked, ['/m/Other']);
      expect(names, ['Other']);
      expect(flags, [
        true,
      ], reason: 'the sheet is told this folder is not the upload\'s own');
      expect(manager.folderAdds.single.path, '/m/Other');
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('Choose folder on its own folder continues the run and shows no '
        'sheet', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      manager.continueAnswer = true;
      var asked = false;

      await c.chooseFolderAgain(
        'need',
        confirm: (_, _, _) async => asked = true,
      );

      expect(manager.continued, [(runId: 'need', path: '/m/Music')]);
      expect(asked, isFalse);
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
      c.dispose();
    });

    test('Choose folder on its own folder shows the read with its count and '
        'Stop; Stop keeps the run waiting and starts nothing', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      manager.continueAnswer = false;
      final gate = Completer<void>();
      manager.onContinue = () => gate.future;
      var asked = false;

      final done = c.chooseFolderAgain(
        'need',
        confirm: (_, _, _) async => asked = true,
      );
      await settle();
      expect(c.folderWalk?.folderName, 'Music');
      expect(c.folderWalk?.audioFound, isNull);
      expect(manager.continueStopped!(), isFalse);

      manager.continueProgress!(4);
      expect(c.folderWalk?.audioFound, 4);

      c.stopFolderWalk();
      expect(c.folderWalk, isNull);
      expect(c.adding, isFalse);
      expect(manager.continueStopped!(), isTrue);

      gate.complete();
      await done;
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
      expect(asked, isFalse);
      expect(c.notice, isNull);
      expect(c.folderWalk, isNull);
      c.dispose();
    });

    test('Choose folder on its own folder: a stopped read that then fails '
        'sets no notice and starts nothing', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      final gate = Completer<void>();
      manager.onContinue = () async {
        await gate.future;
        throw const UploadsUnavailable();
      };
      var asked = false;

      final done = c.chooseFolderAgain(
        'need',
        confirm: (_, _, _) async => asked = true,
      );
      await settle();
      expect(c.folderWalk?.folderName, 'Music');

      c.stopFolderWalk();
      gate.complete();
      await done;

      expect(c.notice, isNull);
      expect(c.adding, isFalse);
      expect(c.folderWalk, isNull);
      expect(asked, isFalse);
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
      c.dispose();
    });

    test('leaving the page does not stop the read of a waiting upload\'s own '
        'folder, and the ended read touches nothing', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      manager.continueAnswer = true;
      final gate = Completer<void>();
      manager.onContinue = () => gate.future;

      final done = c.chooseFolderAgain('need', confirm: answer(true));
      await settle();
      expect(c.folderWalk?.folderName, 'Music');
      final stopped = manager.continueStopped!;

      c.dispose();
      expect(stopped(), isFalse);
      // A ChangeNotifier told after its dispose throws: these must not.
      manager.continueProgress!(3);
      gate.complete();
      await done;

      expect(stopped(), isFalse);
      expect(c.notice, isNull);
      expect(manager.continued, [(runId: 'need', path: '/m/Music')]);
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
    });

    test('Add folder on the folder of a run waiting for it shows the read '
        'while the run continues', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      manager.continueAnswer = true;
      final gate = Completer<void>();
      manager.onContinue = () => gate.future;

      final done = c.addFolder(confirm: answer(true));
      await settle();
      expect(c.folderWalk?.folderName, 'Music');
      manager.continueProgress!(2);
      expect(c.folderWalk?.audioFound, 2);

      gate.complete();
      await done;
      expect(c.folderWalk, isNull);
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('a run cancelled while its folder is walked opens no Add folder '
        'sheet', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add('/m/Music');
      manager.walkResult = walkOf(2);
      // The run's Cancel lands while its folder is walked.
      manager.onContinue = () async {
        container.read(overviewState.notifier).state = withWaitingRun(
          needState: 'cancelled',
        );
        await settle();
      };
      manager.continueAnswer = false;
      var asked = false;

      await c.chooseFolderAgain(
        'need',
        confirm: (_, _, _) async => asked = true,
      );

      expect(manager.continued, [(runId: 'need', path: '/m/Music')]);
      expect(asked, isFalse, reason: 'confirm was not called');
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('Choose folder offline: another folder is refused with the '
        'page\'s reason', () async {
      container.read(overviewState.notifier).state = withWaitingRun(
        availability: UploadsAvailability.offline,
      );
      final c = create();
      await settle();
      picker.folders.add('/m/Other');
      manager.continueAnswer = false;

      await c.chooseFolderAgain('need', confirm: answer(true));

      expect(manager.continued, [(runId: 'need', path: '/m/Other')]);
      expect(manager.walked, isEmpty);
      expect(manager.folderAdds, isEmpty);
      expect(c.notice?.title, 'Unavailable while offline');
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('Choose folder while network features are paused: the refusal names '
        'the page\'s reason', () async {
      container.read(overviewState.notifier).state = withWaitingRun(
        availability: UploadsAvailability.serverBlocked,
      );
      final c = create();
      await settle();
      picker.folders.add('/m/Other');
      manager.continueAnswer = false;

      await c.chooseFolderAgain('need', confirm: answer(true));

      expect(c.notice?.title, 'Unavailable while network features are paused');
      c.dispose();
    });

    test(
      'Choose folder offline: its own folder still continues the run',
      () async {
        container.read(overviewState.notifier).state = withWaitingRun(
          availability: UploadsAvailability.offline,
        );
        final c = create();
        await settle();
        picker.folders.add('/m/Music');
        manager.continueAnswer = true;

        await c.chooseFolderAgain('need', confirm: answer(true));

        expect(manager.continued, [(runId: 'need', path: '/m/Music')]);
        expect(c.notice, isNull);
        expect(manager.walked, isEmpty);
        expect(manager.folderAdds, isEmpty);
        c.dispose();
      },
    );

    test('Choose folder with a cancelled panel does nothing', () async {
      container.read(overviewState.notifier).state = withWaitingRun();
      final c = create();
      await settle();
      picker.folders.add(null);

      await c.chooseFolderAgain('need', confirm: answer(true));

      expect(picker.folderPicks, 1);
      expect(manager.calls, isEmpty);
      expect(c.notice, isNull);
      expect(c.adding, isFalse);
      c.dispose();
    });

    group('offersAddFolder', () {
      tearDown(() => debugDefaultTargetPlatformOverride = null);

      for (final entry in {
        TargetPlatform.macOS: true,
        TargetPlatform.windows: true,
        TargetPlatform.linux: true,
        TargetPlatform.android: false,
        TargetPlatform.iOS: false,
      }.entries) {
        test('${entry.key.name}: ${entry.value}', () {
          debugDefaultTargetPlatformOverride = entry.key;
          final c = create();
          expect(c.offersAddFolder, entry.value);
          c.dispose();
        });
      }
    });
  });

  group('ZIP children', () {
    test('loading, then loaded', () async {
      final c = create();
      expect(c.childrenOf('zip'), isNull);
      final done = c.loadChildren('b-1', 'zip');
      expect(c.childrenOf('zip'), isA<ChildListLoading>());
      children.answer.complete(_zip);
      await done;
      final state = c.childrenOf('zip');
      expect(state, isA<ChildListLoaded>());
      expect((state! as ChildListLoaded).children, same(_zip));
      expect(children.requests, ['b-1/zip']);
      c.dispose();
    });

    test('a failure shows as failed; loading again retries', () async {
      final c = create();
      final done = c.loadChildren('b-1', 'zip');
      children.answer.completeError(Exception('network'));
      await done;
      expect(c.childrenOf('zip'), isA<ChildListFailed>());
      children.answer = Completer()..complete(_zip);
      await c.loadChildren('b-1', 'zip');
      expect(c.childrenOf('zip'), isA<ChildListLoaded>());
      expect(children.requests, hasLength(2));
      c.dispose();
    });

    // The reload after a file's review keeps the list on screen while it
    // runs and when it fails.
    test(
      'a quiet reload keeps the shown list until a new one arrives',
      () async {
        final c = create();
        children.answer.complete(_zip);
        await c.loadChildren('b-1', 'zip');
        final shown = c.childrenOf('zip');

        children.answer = Completer();
        final failing = c.loadChildren('b-1', 'zip', quiet: true);
        expect(c.childrenOf('zip'), same(shown));
        children.answer.completeError(Exception('network'));
        await failing;
        expect(c.childrenOf('zip'), same(shown));

        final next = _zip;
        children.answer = Completer()..complete(next);
        await c.loadChildren('b-1', 'zip', quiet: true);
        expect(c.childrenOf('zip'), isNot(same(shown)));
        expect((c.childrenOf('zip')! as ChildListLoaded).children, same(next));
        expect(children.requests, hasLength(3));
        c.dispose();
      },
    );

    // The server keeps an archive's record for its retention time, then
    // removes it: the read answers 404 `upload_batch_not_found`.
    test('a list the server no longer keeps shows as gone, also on a quiet '
        'reload; any other failure stays failed', () async {
      final c = create();
      final done = c.loadChildren('b-1', 'zip');
      children.answer.completeError(
        apiError(404, 'upload_batch_not_found', retryable: false),
      );
      await done;
      expect(c.childrenOf('zip'), isA<ChildListGone>());

      children.answer = Completer()..complete(_zip);
      await c.loadChildren('b-1', 'zip');
      final shown = c.childrenOf('zip');
      children.answer = Completer()
        ..completeError(
          apiError(404, 'upload_batch_not_found', retryable: false),
        );
      await c.loadChildren('b-1', 'zip', quiet: true);
      expect(c.childrenOf('zip'), isA<ChildListGone>());
      expect(shown, isA<ChildListLoaded>());

      for (final other in <Object>[
        apiError(404, 'upload_item_not_found', retryable: false),
        apiError(503, 'server_busy', retryable: true),
        NetworkException('down', attemptsMade: 1),
      ]) {
        children.answer = Completer()..completeError(other);
        await c.loadChildren('b-1', 'zip');
        expect(c.childrenOf('zip'), isA<ChildListFailed>(), reason: '$other');
      }
      c.dispose();
    });

    test(
      'a quiet reload of a list that never loaded shows its progress',
      () async {
        final c = create();
        final done = c.loadChildren('b-1', 'zip', quiet: true);
        expect(c.childrenOf('zip'), isA<ChildListLoading>());
        children.answer.completeError(Exception('network'));
        await done;
        expect(c.childrenOf('zip'), isA<ChildListFailed>());
        c.dispose();
      },
    );

    test('a list read again while its files are checked replaces the shown '
        'one; a read for an older load does not', () async {
      final c = create();
      var notified = 0;
      c.addListener(() => notified++);
      children.answer.complete(_zip);
      await c.loadChildren('b-1', 'zip');
      final older = children.onRefreshed!;
      const next = ZipChildren(
        children: [],
        valid: 2,
        failed: 0,
        checking: 0,
        cancelled: 0,
        skipped: null,
      );
      notified = 0;
      older(next);
      expect((c.childrenOf('zip')! as ChildListLoaded).children, same(next));
      expect(notified, 1);

      children.answer = Completer()..complete(_zip);
      await c.loadChildren('b-1', 'zip', quiet: true);
      older(next);
      expect((c.childrenOf('zip')! as ChildListLoaded).children, same(_zip));
      c.dispose();
    });

    test(
      'closing the files page, or the Uploads page, stops its reads',
      () async {
        final c = create();
        children.answer.complete(_zip);
        await c.loadChildren('b-1', 'zip');
        c.closeChildren('zip');
        expect(children.closed, ['zip']);
        c.dispose();
        expect(children.closed, ['zip', 'zip']);
        c.closeChildren('zip');
        expect(children.closed, hasLength(2));
      },
    );

    test('an answer after dispose is dropped', () async {
      final c = create();
      final done = c.loadChildren('b-1', 'zip');
      c.dispose();
      children.answer.complete(_zip);
      await done; // no notify-after-dispose error
    });
  });

  // ---- Late child-list answers and picker failures ------------------------

  group('late answers and failures', () {
    const failed = "Something went wrong. Try again.";

    test(
      'a late answer of an older child load never replaces a newer one',
      () async {
        final c = create();
        final first = children.answer;
        final a = c.loadChildren('b-1', 'zip');
        children.answer = Completer();
        final b = c.loadChildren('b-1', 'zip');
        children.answer.complete(_zip);
        await b;
        first.completeError(Exception('late'));
        await a;
        expect(c.childrenOf('zip'), isA<ChildListLoaded>());
        c.dispose();
      },
    );

    test('a picker failure on Add files is explained, never thrown', () async {
      final c = create();
      picker.error = StateError('panel');
      await c.addFiles();
      expect(c.notice?.title, failed);
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('an unexpected manager failure on Add files is explained', () async {
      final c = create();
      picker.queue.add(
        UploadSelection(sources: [await file('a.flac')], unavailable: []),
      );
      manager.addError = StateError('db');
      await c.addFiles();
      expect(c.notice?.title, failed);
      expect(c.adding, isFalse);
      c.dispose();
    });

    test('a reselect failure (picker or manager) is explained', () async {
      final c = create();
      picker.error = StateError('panel');
      await c.reselect('i-1');
      expect(c.notice?.title, failed);
      c.dismissNotice();
      picker.error = null;
      picker.queue.add(
        UploadSelection(sources: [await file('a.flac')], unavailable: []),
      );
      manager.reselectError = StateError('db');
      await c.reselect('i-1');
      expect(c.notice?.title, failed);
      c.dispose();
    });

    test(
      'a second reselect while one is picking does not pick again',
      () async {
        final c = create();
        picker.gate = Completer();
        final first = c.reselect('i-1');
        await settle();
        await c.reselect('i-1');
        picker.gate!.complete();
        await first;
        expect(picker.picks, 1);
        c.dispose();
      },
    );

    test('a cancel for an item this device has no record of says so', () async {
      final c = create();
      manager.cancelError = const UploadIntentMissing();
      await c.cancel('i-1');
      expect(
        c.notice?.title,
        "This file isn't in this device's list of uploads, so nothing "
        'was sent.',
      );
      c.dispose();
    });

    test('a cancel failure is explained, never thrown', () async {
      final c = create();
      manager.cancelError = StateError('db');
      await c.cancel('i-1');
      expect(c.notice?.title, failed);
      c.dispose();
    });
  });

  group('the list reads its rows a page at a time', () {
    late _FakeListReads reads;

    setUp(() {
      reads = _FakeListReads();
      addTearDown(reads.close);
      container.dispose();
      container = ProviderContainer(
        overrides: [
          uploadManagerProvider.overrideWithValue(manager),
          uploadsVisibilityProvider.overrideWithValue(visibility),
          uploadUsageProvider.overrideWith(() => usage),
          sharedPreferencesProvider.overrideWith((_) async => prefs),
          settingsProvider.overrideWith(_Settings.new),
          uploadsListReadsProvider.overrideWithValue(reads),
          uploadsOverviewProvider.overrideWith(
            (ref) => ref.watch(overviewState),
          ),
        ],
      );
    });

    test(
      'the page size is 100 and the count starts when it is first asked',
      () async {
        expect(uploadsListPageSize, 100);
        final c = create();
        expect(reads.countListens, 0);
        expect(c.rowCount, isNull);
        expect(reads.countListens, 1);
        reads.count.add(50000);
        await settle();
        expect(c.rowCount, 50000);
        c.dispose();
      },
    );

    test('a failed read of the row count is exposed, not thrown', () async {
      final errors = <Object>[];
      final done = Completer<void>();
      unawaited(
        runZonedGuarded(
          () async {
            final c = create();
            expect(c.rowsFailed, isFalse);
            expect(c.rowCount, isNull);
            var notified = 0;
            c.addListener(() => notified++);
            final before = notified;
            reads.count.addError(StateError('database is busy'));
            await settle();
            expect(c.rowsFailed, isTrue);
            expect(notified, greaterThan(before));
            c.dispose();
            done.complete();
          },
          (e, _) {
            errors.add(e);
            if (!done.isCompleted) done.complete();
          },
        ),
      );
      await done.future;
      expect(errors, isEmpty);
    });

    test('a failed read of a page is exposed, not thrown', () async {
      final errors = <Object>[];
      final done = Completer<void>();
      unawaited(
        runZonedGuarded(
          () async {
            final c = create();
            c.rowShown(0);
            expect(c.rowsFailed, isFalse);
            reads.pageControllers[0]!.addError(StateError('database is busy'));
            await settle();
            expect(c.rowsFailed, isTrue);
            c.dispose();
            done.complete();
          },
          (e, _) {
            errors.add(e);
            if (!done.isCompleted) done.complete();
          },
        ),
      );
      await done.future;
      expect(errors, isEmpty);
    });

    test(
      'a failed count read is forgotten once the count is read again',
      () async {
        final errors = <Object>[];
        final done = Completer<void>();
        unawaited(
          runZonedGuarded(
            () async {
              final c = create();
              expect(c.rowCount, isNull);
              var notified = 0;
              c.addListener(() => notified++);
              reads.count.addError(StateError('database is busy'));
              await settle();
              expect(c.rowsFailed, isTrue);
              final before = notified;
              reads.count.add(3);
              await settle();
              expect(c.rowsFailed, isFalse);
              expect(c.rowCount, 3);
              expect(notified, greaterThan(before));
              c.dispose();
              done.complete();
            },
            (e, _) {
              errors.add(e);
              if (!done.isCompleted) done.complete();
            },
          ),
        );
        await done.future;
        expect(errors, isEmpty);
      },
    );

    test('a failed page read is forgotten once that page is read again; a '
        'failed page let go stays failed and keeps its listener until its next '
        'value', () async {
      final errors = <Object>[];
      final done = Completer<void>();
      unawaited(
        runZonedGuarded(
          () async {
            final c = create();
            c.rowShown(0);
            reads.pageControllers[0]!.addError(StateError('database is busy'));
            await settle();
            expect(c.rowsFailed, isTrue);
            reads.pageControllers[0]!.add(const []);
            await settle();
            expect(c.rowsFailed, isFalse);
            reads.pageControllers[0]!.addError(StateError('database is busy'));
            await settle();
            expect(c.rowsFailed, isTrue);
            c.rowHidden(0);
            expect(c.rowsFailed, isTrue);
            expect(reads.pageControllers[0]!.hasListener, isTrue);
            var notified = 0;
            c.addListener(() => notified++);
            reads.pageControllers[0]!.add(const []);
            await settle();
            expect(c.rowsFailed, isFalse);
            expect(notified, greaterThan(0));
            c.dispose();
            done.complete();
          },
          (e, _) {
            errors.add(e);
            if (!done.isCompleted) done.complete();
          },
        ),
      );
      await done.future;
      expect(errors, isEmpty);
    });

    test(
      'dispose cancels the listener a failed page kept after it was let go',
      () async {
        final errors = <Object>[];
        final done = Completer<void>();
        unawaited(
          runZonedGuarded(
            () async {
              final c = create();
              c.rowShown(0);
              reads.pageControllers[0]!.addError(
                StateError('database is busy'),
              );
              await settle();
              c.rowHidden(0);
              expect(reads.pageControllers[0]!.hasListener, isTrue);
              c.dispose();
              expect(reads.pageControllers[0]!.hasListener, isFalse);
              done.complete();
            },
            (e, _) {
              errors.add(e);
              if (!done.isCompleted) done.complete();
            },
          ),
        );
        await done.future;
        expect(errors, isEmpty);
      },
    );

    test(
      'one source read again does not hide another that still fails',
      () async {
        final errors = <Object>[];
        final done = Completer<void>();
        unawaited(
          runZonedGuarded(
            () async {
              final c = create();
              expect(c.rowCount, isNull);
              c.rowShown(0);
              reads.count.addError(StateError('database is busy'));
              reads.pageControllers[0]!.addError(
                StateError('database is busy'),
              );
              await settle();
              expect(c.rowsFailed, isTrue);
              reads.pageControllers[0]!.add(const []);
              await settle();
              expect(c.rowsFailed, isTrue);
              reads.count.add(3);
              await settle();
              expect(c.rowsFailed, isFalse);
              c.dispose();
              done.complete();
            },
            (e, _) {
              errors.add(e);
              if (!done.isCompleted) done.complete();
            },
          ),
        );
        await done.future;
        expect(errors, isEmpty);
      },
    );

    test('only the pages with a row on screen are listened to; a page '
        'scrolled away is let go', () async {
      final c = create();
      c.rowShown(0);
      c.rowShown(99);
      c.rowShown(100);
      expect(reads.pageListens.keys, unorderedEquals([0, 100]));
      expect(reads.openPages, unorderedEquals([0, 100]));
      c.rowHidden(99);
      expect(
        reads.openPages,
        unorderedEquals([0, 100]),
        reason: 'row 0 keeps the first page',
      );
      c.rowHidden(0);
      expect(reads.openPages, [100]);
      c.rowShown(25000);
      expect(reads.openPages, unorderedEquals([100, 25000]));
      c.dispose();
      expect(reads.openPages, isEmpty);
    });

    test('a row whose page is not loaded is null, never another row', () async {
      final c = create();
      c.rowShown(250);
      expect(c.rowAt(250), isNull);
      expect(c.rowAt(0), isNull);
      c.dispose();
    });
  });

  group('the files of a ZIP are read a page at a time', () {
    // Three pages of 100 files; [failing] makes the given page fail.
    ({UploadsControls c, FakeUploadsApi api, Set<String> failing}) paged() {
      final api = FakeUploadsApi();
      final failing = <String>{};
      api.onListItems = (batch, after) async {
        if (failing.contains(after)) throw StateError('down');
        final k = after == null ? 0 : int.parse(after.substring(1));
        return UploadItemPage.fromJson({
          'items': [
            for (var n = 0; n < 100; n++)
              {
                ...itemJson('c${k * 100 + n}', state: 'review_ready'),
                'parent_item_uuid': 'zip',
              },
          ],
          'next_after': k < 2 ? 'p${k + 1}' : null,
        });
      };
      final local = ProviderContainer(
        overrides: [
          uploadManagerProvider.overrideWithValue(manager),
          uploadsVisibilityProvider.overrideWithValue(visibility),
          uploadUsageProvider.overrideWith(() => usage),
          sharedPreferencesProvider.overrideWith((_) async => prefs),
          settingsProvider.overrideWith(_Settings.new),
          uploadZipChildrenProvider.overrideWithValue(UploadZipChildren(api)),
          uploadsOverviewProvider.overrideWith((ref) => _emptyOverview),
        ],
      );
      addTearDown(local.dispose);
      return (
        c: local.read(uploadsControllerFactoryProvider)(),
        api: api,
        failing: failing,
      );
    }

    int shownRows(UploadsControls c) =>
        (c.childrenOf('zip')! as ChildListLoaded).children.children.length;

    test('the return from a review keeps every row already read', () async {
      final (:c, :api, failing: _) = paged();
      await c.loadChildren('b-1', 'zip');
      await c.loadMoreChildren('zip');
      await c.loadMoreChildren('zip');
      expect(shownRows(c), 300);
      await c.loadChildren('b-1', 'zip', quiet: true);
      expect(shownRows(c), 300);
      expect(c.childrenHaveMore('zip'), isFalse);
      expect(api.calls.where((x) => x.startsWith('listItems')), hasLength(6));
      c.dispose();
    });

    test(
      'a failed next page is told, and read again only on Try again',
      () async {
        final (:c, :api, :failing) = paged();
        int reads() => api.calls.where((x) => x.startsWith('listItems')).length;
        await c.loadChildren('b-1', 'zip');
        var notified = 0;
        c.addListener(() => notified++);
        failing.add('p1');
        await c.loadMoreChildren('zip');
        expect(c.childrenLoadFailed('zip'), isTrue);
        expect(notified, greaterThan(0));
        expect(shownRows(c), 100);
        expect(reads(), 2);
        await c.loadMoreChildren('zip');
        expect(reads(), 2, reason: 'a rebuild near the end asks nothing');
        failing.clear();
        await c.loadMoreChildren('zip', retry: true);
        expect(reads(), 3);
        expect(c.childrenLoadFailed('zip'), isFalse);
        expect(shownRows(c), 200);
        c.dispose();
      },
    );

    // The server removes an archive's record after its retention time: the
    // next page then answers 404 `upload_batch_not_found`, and asking again
    // cannot help.
    test('a next page of an archive the server no longer keeps reads as '
        'gone, with no Try again', () async {
      final (:c, :api, failing: _) = paged();
      await c.loadChildren('b-1', 'zip');
      final ok = api.onListItems;
      api.onListItems = (batch, after) async {
        if (after == 'p1') {
          throw apiError(404, 'upload_batch_not_found', retryable: false);
        }
        return ok(batch, after);
      };
      await c.loadMoreChildren('zip');
      expect(c.childrenOf('zip'), isA<ChildListGone>());
      expect(c.childrenLoadFailed('zip'), isFalse);
      c.dispose();
    });

    test('any other failure of a next page still offers Try again', () async {
      final (:c, :api, failing: _) = paged();
      await c.loadChildren('b-1', 'zip');
      final ok = api.onListItems;
      Object? error;
      api.onListItems = (batch, after) async {
        final failure = error;
        if (after == 'p1' && failure != null) {
          Error.throwWithStackTrace(failure, StackTrace.current);
        }
        return ok(batch, after);
      };
      for (final other in <Object>[
        apiError(404, 'upload_item_not_found', retryable: false),
        apiError(503, 'server_busy', retryable: true),
        NetworkException('down', attemptsMade: 1),
      ]) {
        error = other;
        await c.loadMoreChildren('zip', retry: true);
        expect(c.childrenOf('zip'), isA<ChildListLoaded>());
        expect(c.childrenLoadFailed('zip'), isTrue);
      }
      c.dispose();
    });

    test('loadMoreChildren reads the next page and shows it; one read at a '
        'time', () async {
      final api = FakeUploadsApi();
      api.onListItems = (batch, after) async {
        final k = after == null ? 0 : int.parse(after.substring(1));
        return UploadItemPage.fromJson({
          'items': [
            for (var n = 0; n < 100; n++)
              {
                ...itemJson('c${k * 100 + n}', state: 'review_ready'),
                'parent_item_uuid': 'zip',
              },
          ],
          'next_after': k < 2 ? 'p${k + 1}' : null,
        });
      };
      final reader = UploadZipChildren(api);
      final local = ProviderContainer(
        overrides: [
          uploadManagerProvider.overrideWithValue(manager),
          uploadsVisibilityProvider.overrideWithValue(visibility),
          uploadUsageProvider.overrideWith(() => usage),
          sharedPreferencesProvider.overrideWith((_) async => prefs),
          settingsProvider.overrideWith(_Settings.new),
          uploadZipChildrenProvider.overrideWithValue(reader),
          uploadsOverviewProvider.overrideWith((ref) => _emptyOverview),
        ],
      );
      addTearDown(local.dispose);
      final c = local.read(uploadsControllerFactoryProvider)();
      await c.loadChildren('b-1', 'zip');
      expect(
        (c.childrenOf('zip')! as ChildListLoaded).children.children,
        hasLength(100),
      );
      expect(c.childrenHaveMore('zip'), isTrue);
      await Future.wait([c.loadMoreChildren('zip'), c.loadMoreChildren('zip')]);
      expect(
        (c.childrenOf('zip')! as ChildListLoaded).children.children,
        hasLength(200),
      );
      await c.loadMoreChildren('zip');
      expect(c.childrenHaveMore('zip'), isFalse);
      expect(api.calls.where((x) => x.startsWith('listItems')), hasLength(3));
      c.dispose();
    });
  });
}

/// The list's reads, with every listener counted.
class _FakeListReads implements UploadsListReads {
  late final count = StreamController<int>(onListen: () => countListens++);

  void close() => unawaited(count.close());
  int countListens = 0;
  final pageListens = <int, int>{};
  final openPages = <int>[];
  final pageControllers = <int, StreamController<List<UploadIntentRecord>>>{};

  @override
  Stream<int> watchRowCount() => count.stream;

  @override
  Stream<List<UploadIntentRecord>> watchPage({
    required int offset,
    required int limit,
  }) {
    late StreamController<List<UploadIntentRecord>> controller;
    controller = StreamController(
      onListen: () {
        pageListens[offset] = (pageListens[offset] ?? 0) + 1;
        openPages.add(offset);
      },
      onCancel: () => openPages.remove(offset),
    );
    pageControllers[offset] = controller;
    addTearDown(() => unawaited(controller.close()));
    return controller.stream;
  }
}
