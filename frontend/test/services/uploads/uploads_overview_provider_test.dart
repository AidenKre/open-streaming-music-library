// The live Uploads page state combines the binding's intents, the
// manager's progress, the offline flag, the server block and the feature
// block (a cached block never enables network work).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:drift/drift.dart' show QueryExecutor, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/uploads_api.dart' show uploadsApiProvider;
import 'package:frontend/database/database.dart'
    show AppDatabase, UploadIntentsCompanion;
import 'package:frontend/models/dto/upload_dtos.dart'
    show UploadBatch, UploadTally, UploadUsage;
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show UploadIntentStore;
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart'
    show UploadRunState;
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

import '../../helpers/fake_session_service.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/query_probes.dart' show RowCounter;
import '../../helpers/run_async_until.dart' show waitForEmission, withinTime;
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart' show testContainer;
import '../../helpers/test_database.dart' show testDatabase;
import '../../helpers/test_offline.dart';
import '../../helpers/upload_intent_record.dart' show seedUploadRun;

class _FakeManager implements UploadManager {
  final progressNotifier = ValueNotifier<Map<String, int>>(const {});
  @override
  ValueListenable<Map<String, int>> get progress => progressNotifier;
  // The uploads another device is sending (none).
  final otherDeviceNotifier = ValueNotifier<Set<String>>(const {});
  @override
  ValueListenable<Set<String>> get otherDeviceSending => otherDeviceNotifier;
  // The server's latest summary per batch (none).
  final batchesNotifier = ValueNotifier<Map<String, UploadBatch>>(const {});
  @override
  ValueListenable<Map<String, UploadBatch>> get batches => batchesNotifier;
  // The runs whose files wait for the server to answer (none).
  final waitingNotifier = ValueNotifier<Set<String>>(const {});
  @override
  ValueListenable<Set<String>> get preparationsWaitingForServer =>
      waitingNotifier;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Adds up the rows the database returns for statements on
/// `upload_intents` while [counting], and keeps each one's text.
class _IntentReads extends RowCounter {
  _IntentReads() : super(where: (sql) => sql.contains('upload_intents'));

  /// The `upload_intents` SELECTs received while [counting], in order.
  final statements = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (counting && where!(statement)) statements.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

const _live = AdvertisedFeature(
  UploadsFeature(version: 1, limits: UploadLimits(maxFilesPerBatch: 7)),
  fromCache: false,
);

void main() {
  late StreamController<Map<String, int>> stateCounts;
  late StreamController<Map<String, Map<String, int>>> runCounts;
  // Completed when the provider listens to the scripted stream: a broadcast
  // stream drops what is added before anyone listens.
  late Completer<void> stateCountsListened;
  late Completer<void> runCountsListened;
  late _FakeManager manager;
  late FakeSessionService session;
  late TestOffline offline;

  setUp(() {
    final stateListened = stateCountsListened = Completer<void>();
    final runListened = runCountsListened = Completer<void>();
    stateCounts = StreamController<Map<String, int>>.broadcast(
      onListen: () {
        if (!stateListened.isCompleted) stateListened.complete();
      },
    );
    runCounts = StreamController<Map<String, Map<String, int>>>.broadcast(
      onListen: () {
        if (!runListened.isCompleted) runListened.complete();
      },
    );
    final m = manager = _FakeManager();
    // Registered before any container, so it runs after every disposal.
    addTearDown(() {
      m.progressNotifier.dispose();
      m.otherDeviceNotifier.dispose();
      m.batchesNotifier.dispose();
    });
    session = FakeSessionService();
    offline = TestOffline(false);
  });
  tearDown(() async {
    await stateCounts.close();
    await runCounts.close();
  });

  ProviderContainer container({
    Future<AdvertisedFeature<UploadsFeature>?> Function()? feature,
  }) => testContainer(
    overrides: [
      uploadStateCountsProvider.overrideWith((ref) => stateCounts.stream),
      uploadRunCountsProvider.overrideWith((ref) async* {
        yield const <String, Map<String, int>>{};
        yield* runCounts.stream;
      }),
      uploadRunsProvider.overrideWith(
        (ref) => Stream.value(const <UploadRun>[]),
      ),
      uploadManagerProvider.overrideWithValue(manager),
      sessionServiceProvider.overrideWithValue(session),
      offlineModeProvider.overrideWith(() => offline),
      uploadsFeatureProvider.overrideWith(
        (ref) => (feature ?? () async => _live)(),
      ),
    ],
  );

  /// Listens (Riverpod 3 pauses unlistened providers) and returns a reader.
  UploadsOverview? Function() watch(ProviderContainer c) {
    final sub = c.listen(uploadsOverviewProvider, (_, _) {});
    return () => sub.read();
  }

  /// The overview's values for [waitForEmission], the current one first.
  void Function() Function(void Function(UploadsOverview? overview) onValue)
  overviewOf(ProviderContainer c) =>
      (onValue) => c
          .listen(
            uploadsOverviewProvider,
            (_, next) => onValue(next),
            fireImmediately: true,
          )
          .close;

  /// [provider]'s values for [waitForEmission], the current one first.
  void Function() Function(void Function(T value) onValue) valuesOf<T>(
    ProviderContainer c,
    ProviderListenable<T> provider,
  ) =>
      (onValue) => c
          .listen<T>(
            provider,
            (_, next) => onValue(next),
            fireImmediately: true,
          )
          .close;

  /// The first overview, loaded, that [matches] holds for; listened before
  /// [trigger] runs.
  Future<UploadsOverview?> overviewWhere(
    ProviderContainer c,
    bool Function(UploadsOverview overview) matches, {
    FutureOr<void> Function()? trigger,
  }) => waitForEmission<UploadsOverview?>(
    subscribe: overviewOf(c),
    matches: (o) => o != null && matches(o),
    trigger: trigger,
  );

  /// The feature block's first answer or error: its terminal state.
  Future<void> featureSettled(ProviderContainer c) =>
      waitForEmission<AsyncValue<AdvertisedFeature<UploadsFeature>?>>(
        subscribe: valuesOf(c, uploadsFeatureProvider),
        matches: (v) => v.hasValue || v.hasError,
      );

  /// Sends [counts] as the state counts once the provider listens; the
  /// overview's first value that [matches] holds for.
  Future<UploadsOverview?> sendStateCounts(
    ProviderContainer c,
    Map<String, int> counts,
    bool Function(UploadsOverview overview) matches,
  ) async {
    await stateCountsListened.future;
    return overviewWhere(c, matches, trigger: () => stateCounts.add(counts));
  }

  test('null until the counts load, then the totals of every intent', () async {
    final c = container();
    final read = watch(c);
    // Every other input is ready; only the state counts are withheld.
    await featureSettled(c);
    await waitForEmission<AsyncValue<Map<String, Map<String, int>>>>(
      subscribe: valuesOf(c, uploadRunCountsProvider),
      matches: (v) => v.hasValue,
    );
    await stateCountsListened.future;
    expect(read(), isNull);
    await sendStateCounts(c, {
      'allocated': 1,
      'review_ready': 1,
    }, (o) => o.counts.total == 2);
    expect(read()!.counts.total, 2);
    expect(read()!.availability, UploadsAvailability.available);
    await sendStateCounts(c, {'imported': 1}, (o) => o.counts.total == 1);
    expect(read()!.counts.total, 1);
    expect(read()!.counts.done, 1);
  });

  test(
    'the totals count intents of no run too, the runs their own, live',
    () async {
      final c = container();
      final read = watch(c);
      await sendStateCounts(c, {'allocated': 1}, (o) => o.counts.total == 1);
      // The one item with no run is counted by itself.
      expect(read()!.counts.total, 1);
      await runCountsListened.future;
      await overviewWhere(
        c,
        (o) => o.counts.total == 50001 && o.counts.done == 10000,
        trigger: () {
          runCounts.add({
            'r1': {'allocated': 40000, 'imported': 10000},
          });
          stateCounts.add({'allocated': 40001, 'imported': 10000});
        },
      );
      expect(read()!.counts.total, 50001);
      expect(read()!.counts.inProgress, 40001);
      expect(read()!.counts.done, 10000);
    },
  );

  test("the manager's progress is live", () async {
    final c = container();
    final read = watch(c);
    await sendStateCounts(c, {'transferring': 1}, (_) => true);
    // No property of the overview shows the progress without a row: the
    // provider it watches is observed.
    await waitForEmission<Map<String, int>>(
      subscribe: valuesOf(c, uploadProgressProvider),
      matches: (p) => p['a'] == 250,
      trigger: () => manager.progressNotifier.value = const {'a': 250},
    );
    expect(c.read(uploadProgressProvider), const {'a': 250});
    expect(read(), isNotNull);
  });

  test("a change of the manager's progress does not rebuild the overview, "
      'which shows no per-file progress', () async {
    final c = container();
    final read = watch(c);
    await sendStateCounts(c, {'transferring': 1}, (o) => o.counts.total == 1);
    final seen = <UploadsOverview?>[];
    final sub = c.listen(uploadsOverviewProvider, (_, next) => seen.add(next));
    addTearDown(sub.close);

    await waitForEmission<Map<String, int>>(
      subscribe: valuesOf(c, uploadProgressProvider),
      matches: (p) => p['a'] == 250,
      trigger: () => manager.progressNotifier.value = const {'a': 250},
    );
    // The next real change is the first the overview shows.
    await overviewWhere(
      c,
      (o) => o.counts.total == 2,
      trigger: () => stateCounts.add({'transferring': 2}),
    );

    expect(seen, hasLength(1), reason: 'only the counts changed it');
    expect(read()!.counts.total, 2);
  });

  test("the manager's other-device reading is live", () async {
    final c = container();
    final read = watch(c);
    await sendStateCounts(c, {'on_other_device': 1}, (_) => true);
    expect(read()!.otherDeviceSending, isEmpty);
    await overviewWhere(
      c,
      (o) => o.otherDeviceSending.contains('b'),
      trigger: () => manager.otherDeviceNotifier.value = const {'b'},
    );
    expect(read()!.otherDeviceSending, {'b'});
  });

  test('offline: network actions off, back on when online again', () async {
    final c = container();
    final read = watch(c);
    await sendStateCounts(c, {
      'review_ready': 1,
    }, (o) => o.counts.readyForReview == 1);
    expect(read()!.counts.readyForReview, 1);
    await overviewWhere(
      c,
      (o) => o.availability == UploadsAvailability.offline,
      trigger: () => offline.set(true),
    );
    expect(read()!.availability, UploadsAvailability.offline);
    expect(read()!.counts.readyForReview, 1);
    await overviewWhere(
      c,
      (o) => o.availability == UploadsAvailability.available,
      trigger: () => offline.set(false),
    );
    expect(read()!.availability, UploadsAvailability.available);
  });

  test('a different server or sign-out pauses network actions, live', () async {
    final c = container();
    final read = watch(c);
    await sendStateCounts(c, {'allocated': 1}, (_) => true);
    await overviewWhere(
      c,
      (o) => o.availability == UploadsAvailability.serverBlocked,
      trigger: () =>
          session.blocked.value = ServerBlockedReason.differentServer,
    );
    expect(
      c.read(uploadsServerBlockedProvider),
      ServerBlockedReason.differentServer,
    );
    expect(read()!.availability, UploadsAvailability.serverBlocked);
    // Both reasons read as serverBlocked: the reason itself is observed.
    await waitForEmission<ServerBlockedReason>(
      subscribe: valuesOf(c, uploadsServerBlockedProvider),
      matches: (r) => r == ServerBlockedReason.signedOut,
      trigger: () => session.blocked.value = ServerBlockedReason.signedOut,
    );
    expect(read()!.availability, UploadsAvailability.serverBlocked);
    await overviewWhere(
      c,
      (o) => o.availability == UploadsAvailability.available,
      trigger: () => session.blocked.value = ServerBlockedReason.none,
    );
    expect(read()!.availability, UploadsAvailability.available);
  });

  test('a cached block never enables network actions (SC-03)', () async {
    final c = container(
      feature: () async =>
          const AdvertisedFeature(UploadsFeature(version: 1), fromCache: true),
    );
    final read = watch(c);
    await featureSettled(c);
    await sendStateCounts(c, {'allocated': 1}, (_) => true);
    expect(read()!.availability, UploadsAvailability.cachedOnly);
    expect(read()!.canAddFiles, isFalse);
  });

  test('a block still loading is not network-usable', () async {
    final never = Completer<AdvertisedFeature<UploadsFeature>?>();
    final c = container(feature: () => never.future);
    final read = watch(c);
    await sendStateCounts(c, {'allocated': 1}, (_) => true);
    expect(read()!.availability, UploadsAvailability.cachedOnly);
  });

  test('no block: not advertised', () async {
    final c = container(feature: () async => null);
    final read = watch(c);
    await featureSettled(c);
    await sendStateCounts(c, const {}, (_) => true);
    expect(read()!.availability, UploadsAvailability.notAdvertised);
    expect(read()!.counts.total, 0);
  });

  group('nothing known about the server', () {
    Future<AdvertisedFeature<UploadsFeature>?> unknown() =>
        Future.error(const FeatureInfoUnknown());

    test(
      'online: waiting for the server to answer, not "not offered"',
      () async {
        final c = container(feature: unknown);
        final read = watch(c);
        await featureSettled(c);
        await sendStateCounts(c, {'allocated': 1}, (_) => true);
        expect(read()!.availability, UploadsAvailability.cachedOnly);
        expect(read()!.canAddFiles, isFalse);
      },
    );

    test('offline keeps its place in the order', () async {
      offline = TestOffline(true);
      final c = container(feature: unknown);
      final read = watch(c);
      await featureSettled(c);
      await sendStateCounts(c, const {}, (_) => true);
      expect(read()!.availability, UploadsAvailability.offline);
    });

    test('a blocked server keeps its place in the order', () async {
      session.blocked.value = ServerBlockedReason.differentServer;
      final c = container(feature: unknown);
      final read = watch(c);
      await featureSettled(c);
      await sendStateCounts(c, const {}, (_) => true);
      expect(read()!.availability, UploadsAvailability.serverBlocked);
    });

    test('any other error still reads as no block', () async {
      final c = container(feature: () => Future.error(StateError('boom')));
      final read = watch(c);
      await featureSettled(c);
      await sendStateCounts(c, const {}, (_) => true);
      expect(read()!.availability, UploadsAvailability.notAdvertised);
    });
  });

  test('with 512 intents the overview reads no intent row, and one write '
      'reads none either', () async {
    final counter = _IntentReads();
    final db = testDatabase(interceptor: counter);
    final token = await seedTestBinding(db, reconciled: true);
    await db.batch((b) {
      for (var n = 0; n < 512; n++) {
        b.insert(
          db.uploadIntents,
          UploadIntentsCompanion.insert(
            itemUuid: 'i-$n',
            batchUuid: 'b-${n % 500}',
            selectionIndex: n,
            displayName: 'f$n.flac',
            lastState: n % 2 == 0 ? 'imported' : 'allocated',
            localBindingId: token,
            createdAt: 1,
            updatedAt: 1,
            runId: Value(n % 5 == 0 ? null : 'run-${n % 2}'),
          ),
        );
      }
    });
    final c = testContainer(
      db: db,
      overrides: [
        uploadManagerProvider.overrideWithValue(manager),
        sessionServiceProvider.overrideWithValue(session),
        offlineModeProvider.overrideWith(() => offline),
        uploadsFeatureProvider.overrideWith((ref) async => _live),
      ],
    );
    counter
      ..rows = 0
      ..counting = true;
    final read = watch(c);
    await overviewWhere(c, (o) => o.counts.total == 512);
    await waitForEmission<AsyncValue<Map<String, Map<String, int>>>>(
      subscribe: valuesOf(c, uploadRunCountsProvider),
      matches: (v) => v.hasValue,
    );
    expect(read()!.counts.total, 512);
    expect(c.read(uploadStateCountsProvider).value, {
      'imported': 256,
      'allocated': 256,
    });
    // Every fifth row has no run: the runs hold 409 of the 512.
    expect(c.read(uploadRunCountsProvider).value, {
      'run-0': {'imported': 204},
      'run-1': {'allocated': 205},
    });

    final runsChanged =
        waitForEmission<AsyncValue<Map<String, Map<String, int>>>>(
          subscribe: valuesOf(c, uploadRunCountsProvider),
          matches: (v) => v.value?['run-1']?['imported'] == 1,
        );
    final stateChanged = waitForEmission<AsyncValue<Map<String, int>>>(
      subscribe: valuesOf(c, uploadStateCountsProvider),
      matches: (v) => v.value?['imported'] == 257,
    );
    await overviewWhere(
      c,
      (o) => o.counts.done == 257,
      trigger: () => db.customUpdate(
        "UPDATE upload_intents SET last_state = 'imported' "
        "WHERE item_uuid = 'i-1'",
        updates: {db.uploadIntents},
      ),
    );
    await runsChanged;
    await stateChanged;
    counter.counting = false;
    expect(read()!.counts.done, 257);
    expect(read()!.counts.total, 512);
    expect(c.read(uploadStateCountsProvider).value, {
      'imported': 257,
      'allocated': 255,
    });
    expect(c.read(uploadRunCountsProvider).value, {
      'run-0': {'imported': 204},
      'run-1': {'allocated': 204, 'imported': 1},
    });
    // Only the grouped answers: a handful of rows, never one per intent.
    expect(counter.rows, lessThan(100));
    expect(counter.statements, contains(UploadIntentStore.topLevelCountsSql));
    expect(counter.statements, contains(UploadIntentStore.runCountsSql));
    expect(
      counter.statements,
      everyElement(allOf(contains('COUNT(*)'), contains('GROUP BY'))),
      reason: 'no intent row is read, only grouped counts',
    );
  });

  test("a batch the manager's batches adds shows in the run's tally line, "
      'live', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db, reconciled: true);
    await seedUploadRun(
      db,
      runId: 'r1',
      bindingToken: token,
      state: 'sending',
      filesFound: 10,
    );
    for (final n in [0, 1]) {
      await db
          .into(db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: 'i-$n',
              batchUuid: 'b-1',
              selectionIndex: n,
              displayName: 'f$n.flac',
              lastState: 'allocated',
              localBindingId: token,
              createdAt: 1,
              updatedAt: 1,
              runId: const Value('r1'),
            ),
          );
    }
    final c = testContainer(
      db: db,
      overrides: [
        uploadManagerProvider.overrideWithValue(manager),
        sessionServiceProvider.overrideWithValue(session),
        offlineModeProvider.overrideWith(() => offline),
        uploadsFeatureProvider.overrideWith((ref) async => _live),
      ],
    );
    final read = watch(c);
    await waitForEmission<UploadsOverview?>(
      subscribe: overviewOf(c),
      matches: (o) => o != null && o.runs.length == 1,
    );
    expect(read()!.runs.single.tallyLine, '10 files');
    expect(read()!.otherBatches, isEmpty);

    UploadBatch batch(String id, UploadTally tally, {int? importFailed}) =>
        UploadBatch(
          batchUuid: id,
          label: null,
          createdAt: 1,
          updatedAt: 1,
          itemCount: tally.total,
          stateCounts: const {},
          itemsPath: '/tracks/uploads/$id/items',
          tally: tally,
          importFailed: importFailed,
        );
    final batchesShown = waitForEmission<UploadsOverview?>(
      subscribe: overviewOf(c),
      matches: (o) =>
          o != null && o.otherBatches.any((b) => b.batchUuid == 'elsewhere'),
    );
    manager.batchesNotifier.value = {
      'b-1': batch(
        'b-1',
        const UploadTally(
          imported: 2,
          skipped: 0,
          needReview: 0,
          failed: 0,
          waitingToCheck: 0,
          queued: 0,
          uploading: 0,
          importing: 0,
          cancelled: 0,
          expired: 0,
        ),
        importFailed: 1,
      ),
      'elsewhere': batch(
        'elsewhere',
        const UploadTally(
          imported: 0,
          skipped: 0,
          needReview: 4,
          failed: 0,
          waitingToCheck: 0,
          queued: 0,
          uploading: 0,
          importing: 0,
          cancelled: 0,
          expired: 0,
        ),
      ),
    };
    await batchesShown;
    expect(c.read(uploadBatchesProvider).keys, {'b-1', 'elsewhere'});
    expect(read()!.runs.single.tallyLine, '10 files · 2 imported');
    expect(read()!.runs.single.importFailed, 1);
    expect(read()!.otherBatches.single.batchUuid, 'elsewhere');
    expect(read()!.otherBatches.single.tallyLine, '4 files · 4 need review');
  });

  test('the tally reads name every batch they were read for, a batch with '
      'no row here too', () async {
    final db = testDatabase();
    await seedTestBinding(db, reconciled: true);
    final c = testContainer(
      db: db,
      overrides: [
        uploadManagerProvider.overrideWithValue(manager),
        sessionServiceProvider.overrideWithValue(session),
        offlineModeProvider.overrideWith(() => offline),
        uploadsFeatureProvider.overrideWith((ref) async => _live),
      ],
    );
    manager.batchesNotifier.value = {
      'elsewhere': UploadBatch(
        batchUuid: 'elsewhere',
        label: null,
        createdAt: 1,
        updatedAt: 1,
        itemCount: 0,
        stateCounts: const {},
        itemsPath: '/tracks/uploads/elsewhere/items',
      ),
    };
    final reads = await c.read(uploadTallyReadsProvider.future);
    expect(reads.batchesRead, {'elsewhere'});
    expect(reads.batchRuns, isEmpty);
  });

  group('the run rows', () {
    late AppDatabase db;
    late String token;
    late ProviderContainer c;

    setUp(() async {
      db = testDatabase();
      token = await seedTestBinding(db, reconciled: true);
      c = testContainer(
        db: db,
        overrides: [
          uploadManagerProvider.overrideWithValue(manager),
          sessionServiceProvider.overrideWithValue(session),
          offlineModeProvider.overrideWith(() => offline),
          uploadsFeatureProvider.overrideWith((ref) async => _live),
        ],
      );
    });

    final reads = <List<UploadRun>>[];

    /// Listens to the run rows; every read lands in [reads].
    void listenToRuns() {
      final sub = c.listen(
        uploadRunsProvider,
        (_, next) => next.whenData(reads.add),
        fireImmediately: true,
      );
      addTearDown(sub.close);
    }

    /// A one-shot signal, armed when called: the first read of the run rows
    /// (the current one included) that [matches] holds for.
    Future<void> runsRead(bool Function(List<UploadRun> runs) matches) =>
        waitForEmission<AsyncValue<List<UploadRun>>>(
          subscribe: (onValue) => c
              .listen(
                uploadRunsProvider,
                (_, next) => onValue(next),
                fireImmediately: true,
              )
              .close,
          matches: (v) => v is AsyncData<List<UploadRun>> && matches(v.value),
        );

    Future<void> insertRun() => seedUploadRun(
      db,
      runId: 'r1',
      bindingToken: token,
      state: 'preparing',
      filesFound: 10,
      filesPrepared: 2,
    );

    test('a run whose every file was skipped has no intent and still '
        'appears; a change of only its row is read again', () async {
      listenToRuns();
      await runsRead((_) => true);
      expect(reads.last, isEmpty);

      final inserted = runsRead((runs) => runs.isNotEmpty);
      await insertRun();
      await inserted;
      expect([for (final r in reads.last) r.runId], ['r1']);
      expect(reads.last.single.filesPrepared, 2);

      final prepared = runsRead((runs) => runs.single.filesPrepared == 7);
      await db.customUpdate(
        "UPDATE upload_runs SET files_prepared = 7, updated_at = 2 "
        "WHERE run_id = 'r1'",
        updates: {db.uploadRuns},
      );
      await prepared;
      expect(reads.last.single.filesPrepared, 7);

      final done = runsRead((runs) => runs.single.state == UploadRunState.done);
      await db.customUpdate(
        "UPDATE upload_runs SET state = 'done', updated_at = 3 "
        "WHERE run_id = 'r1'",
        updates: {db.uploadRuns},
      );
      await done;
      expect(reads.last.single.state, UploadRunState.done);
    });

    test(
      'a write that changes no run row reads the rows again no more',
      () async {
        await insertRun();
        listenToRuns();
        await runsRead((_) => true);
        // A first real change, so that every read of the first load has landed
        // before the count below is taken.
        final first = runsRead((runs) => runs.single.filesPrepared == 3);
        await db.customUpdate(
          "UPDATE upload_runs SET files_prepared = 3, updated_at = 2 "
          "WHERE run_id = 'r1'",
          updates: {db.uploadRuns},
        );
        await first;
        final before = reads.length;

        await db.customUpdate(
          "UPDATE upload_runs SET files_prepared = 3 WHERE run_id = 'r1'",
          updates: {db.uploadRuns},
        );
        // A real change after the no-op: when its read has landed, the no-op's
        // read would have landed before it.
        final real = runsRead((runs) => runs.single.filesPrepared == 9);
        await db.customUpdate(
          "UPDATE upload_runs SET files_prepared = 9, updated_at = 5 "
          "WHERE run_id = 'r1'",
          updates: {db.uploadRuns},
        );
        await real;

        expect(
          reads.length,
          before + 1,
          reason:
              'nothing changed in the first write, so nothing was read for it',
        );
      },
    );
  });

  group('the storage line', () {
    test(
      'is read when the last local upload ends, before any timer tick',
      () async {
        final usageRead = Completer<void>();
        var reads = 0;
        final api = FakeUploadsApi()
          ..onUsage = () async {
            reads++;
            if (!usageRead.isCompleted) usageRead.complete();
            return UploadUsage(
              libraryBytes: 1,
              librarySizesUnknown: 0,
              waitingBytes: 0,
              waitingToCheck: 0,
              limit: const SizeLimitNone(),
            );
          };
        final c = testContainer(
          overrides: [
            uploadsApiProvider.overrideWithValue(api),
            uploadStateCountsProvider.overrideWith((ref) => stateCounts.stream),
            uploadManagerProvider.overrideWithValue(manager),
          ],
        );
        final sub = c.listen(uploadUsageProvider, (_, _) {});
        addTearDown(sub.close);
        await stateCountsListened.future;

        stateCounts.add({'transferring': 1});
        await pumpEventQueue();
        expect(reads, 0, reason: 'work started: nothing is read before a tick');

        // No batch changed and the timer was never advanced.
        stateCounts.add({'imported': 1});
        await withinTime(
          usageRead.future,
          limit: const Duration(seconds: 2),
          reason: 'a read of the usage after the last local upload ended',
        );
        expect(reads, 1);
      },
    );
  });
}
