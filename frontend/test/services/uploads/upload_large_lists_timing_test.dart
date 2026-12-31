// Large lists: from the moment the Uploads page turns visible until the
// manager and the page are idle, the same statements run whether the sign-in
// holds 5,000 or 50,000 uploads or one ZIP of 100,000 files. The real upload
// manager (its fake API answers empty listings) and the real overview
// provider run; every statement that reaches SQLite is recorded and
// plan-checked. No statement returns more rows than one page of the list.
import 'dart:async';

import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Ref;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/uploads_overview.dart' show UploadRow;
import 'package:frontend/services/uploads/uploads_overview_provider.dart'
    show uploadsListPageSize;
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/uploads/uploads_controller.dart'
    show UploadsController, uploadsControllerFactoryProvider;
import 'package:frontend/ui/uploads/uploads_page.dart';

import '../../helpers/fake_session_service.dart';
import '../../helpers/seed_intents.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/upload_manager_harness.dart';
import '../../ui/browse_harness.dart';
import '../../ui/fake_session_controls.dart';

typedef _Query = ({
  String sql,
  List<Object?> args,
  int rows,
  List<String> plan,
});

/// Records every statement that reaches SQLite with its arguments and the
/// number of rows it returned.
class _Recorder extends QueryInterceptor {
  final queries = <_Query>[];
  bool on = false;

  Future<T> _record<T>(
    String statement,
    List<Object?> args,
    Future<T> Function() run,
    int Function(T result) rowsOf,
  ) async {
    final result = await run();
    if (on) {
      queries.add((
        sql: statement,
        args: args,
        rows: rowsOf(result),
        plan: const [],
      ));
    }
    return result;
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _record(
    statement,
    args,
    () => super.runSelect(executor, statement, args),
    (rows) => rows.length,
  );

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _record(
    statement,
    args,
    () => super.runInsert(executor, statement, args),
    (_) => 0,
  );

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _record(
    statement,
    args,
    () => super.runUpdate(executor, statement, args),
    (_) => 0,
  );

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _record(
    statement,
    args,
    () => super.runDelete(executor, statement, args),
    (_) => 0,
  );
}

/// The page's real controller, reporting the page's entry to the foreground
/// and the moment it hands out the first row of the list.
class _ObservedController extends UploadsController {
  _ObservedController(
    super.ref, {
    required this.onForeground,
    required this.firstRow,
  });

  final void Function() onForeground;
  final Completer<void> firstRow;

  @override
  void setPageVisible(bool visible) {
    super.setPageVisible(visible);
    if (visible) onForeground();
  }

  @override
  UploadRow? rowAt(int index) {
    final row = super.rowAt(index);
    if (index == 0 && row?.itemUuid == 'i-000000' && !firstRow.isCompleted) {
      firstRow.complete();
    }
    return row;
  }
}

const _uploads = AdvertisedFeature(
  UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 2)),
  fromCache: false,
);

/// The intents of [openPage], in one statement: `k` below [top] is a
/// top-level row of `run-0` (allocated below [queued], then [waitingState]
/// up to [picked], then imported), the rest are files of the ZIP
/// `i-000000`; only the first [picked] rows have a digest and a length.
Future<void> _seedPage(
  AppDatabase db,
  String token, {
  required int top,
  required int children,
  required int queued,
  required int picked,
  required String waitingState,
}) => seedIntentSequence(
  db,
  top + children,
  projection:
      "printf('i-%06d', k), 'b-' || (k / 100), k % 100, "
      "'f' || k || '.flac', "
      "CASE WHEN k >= ?2 THEN 'review_ready' WHEN k < ?3 THEN 'allocated' "
      "WHEN k < ?4 THEN ?5 ELSE 'imported' END, "
      '?6, 1000 + k, 1, '
      "CASE WHEN k >= ?2 THEN NULL ELSE 'run-0' END, "
      "CASE WHEN k >= ?2 THEN 'i-000000' END, "
      "CASE WHEN k < ?4 THEN 's' || k END, "
      'CASE WHEN k < ?4 THEN 1 END',
  variables: [
    Variable<int>(top),
    Variable<int>(queued),
    Variable<int>(picked),
    Variable<String>(waitingState),
    Variable<String>(token),
  ],
);

void main() {
  /// Opens the Uploads page over the real manager and overview, and returns
  /// every statement run from the moment the page turns visible until the
  /// manager and the page are idle.
  Future<({List<_Query> queries, int runRows})> openPage(
    WidgetTester tester, {
    required int top,
    required int children,
    int queued = 0,
    int waiting = 0,
    String waitingState = 'allocating',
    bool refuseAllocation = false,
  }) async {
    final recorder = _Recorder();
    final visibility = NotifierUploadsVisibility();
    addTearDown(visibility.dispose);
    // Real file and database work: outside the test's fake clock.
    final (harness, browse) = (await tester.runAsync(() async {
      final h = await UploadHarness.create(
        interceptor: recorder,
        visible: visibility.visible,
      );
      return (h, await BrowseHarness.create(h.db));
    }))!;
    final db = harness.db;
    var mounted = false;
    var cleaned = false;
    // The one way out, on success and failure: the page unmounts before the
    // database closes, and a failed run does not hold the test open.
    Future<void> cleanup() async {
      if (cleaned) return;
      cleaned = true;
      if (mounted) await teardownTree(tester);
      await tester.runAsync(
        () => Future.wait([
          harness.dispose(),
          browse.dispose(),
        ]).timeout(const Duration(seconds: 10)),
      );
    }

    addTearDown(cleanup);
    try {
      final token = harness.token;
      if (refuseAllocation) {
        // The server answers each allocation with a transient failure, so
        // the waiting files stay where they are and the next pass reads them
        // again.
        harness.api.onAllocate = (_) async => throw StateError('refused');
      }
      if (queued + waiting > 0) {
        // The files already queued are not being sent while the test reads:
        // no transfer starts.
        harness.feature = const AdvertisedFeature(
          UploadsFeature(
            version: 1,
            limits: UploadLimits(receivesPerDevice: 0),
          ),
          fromCache: false,
        );
      }
      await tester.runAsync(() async {
        await db
            .into(db.uploadRuns)
            .insert(
              UploadRunsCompanion.insert(
                runId: 'run-0',
                localBindingId: token,
                kind: 'files',
                label: 'Files',
                autoImport: false,
                state: 'sending',
                createdAt: 1,
                updatedAt: 1,
              ),
            );
        await _seedPage(
          db,
          token,
          top: top,
          children: children,
          queued: queued,
          picked: queued + waiting,
          waitingState: waitingState,
        );
        // The sign-in is verified and the passes it starts have ended before
        // the page opens.
        await verifyGate(
          harness.gate,
          url: 'http://test',
          instanceId: harness.instanceId,
        );
        await harness.manager.idle();
      });
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // Armed before the page mounts: the real controller reports the page's
      // entry to the foreground and the first row it hands out.
      var foregroundCalls = 0;
      var managerIdle = false;
      final firstRow = Completer<void>();
      void onForeground() => foregroundCalls++;

      recorder.on = true;
      mounted = true;
      await tester.pumpWidget(
        browse.wrap(
          const UploadsPage(),
          overrides: [
            sessionControlsProvider.overrideWithValue(FakeSessionControls()),
            sessionServiceProvider.overrideWithValue(FakeSessionService()),
            uploadsFeatureProvider.overrideWith((ref) async => _uploads),
            uploadManagerProvider.overrideWithValue(harness.manager),
            uploadsVisibilityProvider.overrideWithValue(visibility),
            uploadsControllerFactoryProvider.overrideWith(
              (Ref ref) =>
                  () => _ObservedController(
                    ref,
                    onForeground: onForeground,
                    firstRow: firstRow,
                  ),
            ),
          ],
        ),
      );
      expect(foregroundCalls, 1, reason: 'the page entered the foreground');
      // The harness builds the manager inside runAsync, so its passes finish
      // on the real event loop and need frames between: hop there until the
      // manager's own idle signal fires.
      unawaited(harness.manager.idle().then((_) => managerIdle = true));
      for (var round = 0; !managerIdle; round++) {
        if (round == 200) fail('the manager did not become idle');
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }
      // Virtual frames: the overview, the count, the page of rows delivered
      // and the frame that renders it.
      for (var k = 0; k < 4; k++) {
        await tester.pump();
      }
      expect(managerIdle, isTrue, reason: 'the manager idle');
      expect(firstRow.isCompleted, isTrue, reason: 'the first row delivered');
      recorder.on = false;
      final firstRowShown = find.text('f0.flac').evaluate().isNotEmpty;
      final visibleNow = visibility.visible.value;

      final (runRows, queries) = (await tester.runAsync(() async {
        final runs = await db
            .customSelect('SELECT COUNT(*) AS n FROM upload_runs')
            .getSingle();
        // One plan for each distinct statement and arguments, shared by
        // every time it ran.
        final plans = <String, List<String>>{};
        final queries = <_Query>[];
        for (final q in recorder.queries) {
          if (!q.sql.contains('upload_intents') &&
              !q.sql.contains('upload_runs')) {
            continue;
          }
          final key = [
            q.sql,
            for (final a in q.args) '${a.runtimeType}:$a',
          ].join('\u0000');
          final plan = plans[key] ??= [
            for (final r
                in await db
                    .customSelect(
                      'EXPLAIN QUERY PLAN ${q.sql}',
                      variables: [for (final a in q.args) Variable<Object>(a)],
                    )
                    .get())
              r.read<String>('detail'),
          ];
          queries.add((sql: q.sql, args: q.args, rows: q.rows, plan: plan));
        }
        return (runs.read<int>('n'), queries);
      }))!;
      await cleanup();
      // After the page is gone: a failure must not leave it mounted.
      expect(visibleNow, isTrue, reason: 'the page turned visible');
      expect(firstRowShown, isTrue, reason: 'the first row is on screen');
      return (queries: queries, runRows: runRows);
    } finally {
      await cleanup();
    }
  }

  final scenarios = <(String, int, int)>[
    ('5,000 uploads', 5000, 0),
    ('50,000 uploads', 50000, 0),
    ('one ZIP of 100,000 files', 1, 100000),
  ];

  /// Every statement of [name] goes through an index (a scan only of the
  /// few run rows) and returns no more than [maxRows] rows (one page of the
  /// list unless said otherwise).
  void expectPaged(
    String name,
    List<_Query> queries, {
    int maxRows = uploadsListPageSize,
  }) {
    for (final q in queries) {
      // Reason: row counts and query plans are the evidence this test reports.
      // ignore: avoid_print
      print(
        '[$name] ${q.rows} rows  '
        '${q.sql.replaceAll(RegExp(r"\s+"), " ")}'
        '\n    plan: ${q.plan}',
      );
      // upload_runs holds one row for each upload started on this sign-in
      // and is pruned 30 days after a run ended, so a scan of its few rows
      // (and the temporary B-tree that orders them) costs less than an index.
      // A scan of the constant row of SELECT EXISTS reads no table.
      final runsScans = {
        'SCAN upload_runs',
        'SCAN CONSTANT ROW',
        for (final m in RegExp(
          r'"?upload_runs"?\s+(?:AS\s+)?(\w+)',
        ).allMatches(q.sql))
          'SCAN ${m.group(1)}',
      };
      expect(
        q.plan.where((d) => d.startsWith('SCAN ') && !runsScans.contains(d)),
        isEmpty,
        reason: '$name: a full scan:\n${q.sql}\n${q.plan}',
      );
      if (q.sql.contains('upload_intents')) {
        expect(
          q.plan.any((d) => d.contains('INDEX')),
          isTrue,
          reason: '$name: no index in the plan:\n${q.sql}\n${q.plan}',
        );
      }
      expect(
        q.rows,
        lessThanOrEqualTo(maxRows),
        reason: '$name: more than $maxRows rows:\n${q.sql}',
      );
    }
  }

  testWidgets('from visible to idle the same statements run at every size, '
      'each through an index, none reading more than a page', (tester) async {
    final counts = <String, int>{};
    final runRows = <String, int>{};
    for (final (name, top, children) in scenarios) {
      final (:queries, runRows: runs) = await openPage(
        tester,
        top: top,
        children: children,
      );
      counts[name] = queries.length;
      runRows[name] = runs;
      expectPaged(name, queries);
    }
    // Reason: statement counts and run rows are the evidence this test reports.
    // ignore: avoid_print
    print('statements from visible to idle: $counts; runs: $runRows');
    // The scan of upload_runs is allowed only because it does not grow with
    // the number of intents.
    expect(
      runRows['5,000 uploads'],
      runRows['50,000 uploads'],
      reason: '$runRows',
    );
    expect(counts.values.toSet(), hasLength(1), reason: '$counts');
    expect(counts.values.first, greaterThan(0));
  });

  testWidgets('with 49,800 files waiting for their turn and 200 queued, no '
      'read of a pass is larger than a page', (tester) async {
    // The bound is the window of files allocated and not yet sent: no read
    // grows with the number of files that wait for their turn.
    const window = UploadManager.unsentWindow;
    final rowsRead = <int, int>{};
    for (final waiting in [9800, 49800]) {
      final name = '$waiting waiting and $window queued';
      final (:queries, runRows: _) = await openPage(
        tester,
        top: waiting + window,
        children: 0,
        queued: window,
        waiting: waiting,
      );
      expect(queries, isNotEmpty);
      expectPaged(name, queries, maxRows: window);
      rowsRead[waiting] = queries.fold(0, (sum, q) => sum + q.rows);
    }
    expect(rowsRead[49800], rowsRead[9800], reason: '$rowsRead');
  });

  bool readsOldestWaiting(_Query q) =>
      q.sql.contains('LIMIT') &&
      q.sql.contains('upload_intents') &&
      q.args.contains('allocating');

  testWidgets('with room in the window the read of waiting files runs, reads '
      'at most the window and the same rows at every size', (tester) async {
    // One file short of the window is queued and the server refuses each
    // allocation, so the room is 1 and the waiting files stay.
    const window = UploadManager.unsentWindow;
    final rowsRead = <int, int>{};
    final oldestRows = <int, int>{};
    for (final waiting in [9800, 49800]) {
      final name = '$waiting waiting and ${window - 1} queued';
      final (:queries, runRows: _) = await openPage(
        tester,
        top: waiting + window - 1,
        children: 0,
        queued: window - 1,
        waiting: waiting,
        refuseAllocation: true,
      );
      expect(queries, isNotEmpty);
      expectPaged(name, queries, maxRows: window);
      final oldest = queries.where(readsOldestWaiting).toList();
      expect(
        oldest,
        isNotEmpty,
        reason: '$name: the read of waiting files did not run',
      );
      oldestRows[waiting] = oldest.fold(0, (sum, q) => sum + q.rows);
      rowsRead[waiting] = queries.fold(0, (sum, q) => sum + q.rows);
    }
    expect(oldestRows[49800], oldestRows[9800], reason: '$oldestRows');
    expect(rowsRead[49800], rowsRead[9800], reason: '$rowsRead');
  });

  testWidgets('with the waiting files at the server in validating, the poll '
      'reads each batch and state once and no row of a file', (tester) async {
    const window = UploadManager.unsentWindow;
    final rowsRead = <int, int>{};
    for (final waiting in [9800, 49800]) {
      final name = '$waiting validating';
      final (:queries, runRows: _) = await openPage(
        tester,
        top: waiting,
        children: 0,
        waiting: waiting,
        waitingState: 'validating',
      );
      expect(queries, isNotEmpty);
      // The poll's read returns a row per batch and state (100 files a
      // batch here), so its rows grow with the batches, never with the files.
      expectPaged(name, queries, maxRows: waiting ~/ 100 + window);
      final states = queries
          .where((q) => q.sql.contains('GROUP BY') && q.sql.contains('MIN('))
          .toList();
      expect(
        states,
        isNotEmpty,
        reason: '$name: the read of the batches\' states did not run',
      );
      expect(
        states.every((q) => q.rows == waiting ~/ 100),
        isTrue,
        reason: '$name: ${states.map((q) => q.rows)}',
      );
      rowsRead[waiting] = queries.fold(0, (sum, q) => sum + q.rows);
    }
    // Reason: the rows read are the evidence this test reports.
    // ignore: avoid_print
    print('[PM2-04] rows read: $rowsRead');
  });
}
