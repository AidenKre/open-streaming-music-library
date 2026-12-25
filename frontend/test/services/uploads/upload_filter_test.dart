// The state chips of the Uploads list: which rows each one lists and counts,
// that its pages are full, ordered and live, what Dismiss takes off them, and
// what they read.
import 'dart:async' show unawaited;

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/seed_intents.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart' show seedUploadRun;
import '../../helpers/upload_state_chips.dart';

late AppDatabase _db;
late RowCounter _counter;
late UploadIntentStore _store;
late UploadsListReads _reads;
late String _token;

Future<void> _row(
  String item,
  String state, {
  String batch = 'b-1',
  int index = 0,
  int createdAt = 1,
  int updatedAt = 1,
  String? binding,
  String? parent,
  String? code,
  String? sha256,
  String? run,
}) => _db
    .into(_db.uploadIntents)
    .insert(
      UploadIntentsCompanion.insert(
        itemUuid: item,
        batchUuid: batch,
        selectionIndex: index,
        displayName: '$item.flac',
        lastState: state,
        localBindingId: binding ?? _token,
        createdAt: createdAt,
        updatedAt: updatedAt,
        parentItemUuid: Value(parent),
        lastErrorCode: Value(code),
        expectedSha256: Value(sha256),
        runId: Value(run),
      ),
    );

Future<void> _run(String id, String state) =>
    seedUploadRun(_db, runId: id, bindingToken: _token, state: state);

Future<void> _setState(String item, String state) => _db.customUpdate(
  'UPDATE upload_intents SET last_state = ? WHERE item_uuid = ?',
  variables: [Variable<String>(state), Variable<String>(item)],
  updates: {_db.uploadIntents},
);

Future<List<String>> _page(
  UploadFilter filter, {
  int offset = 0,
  int limit = 100,
}) async => [
  for (final r in await _store.page(
    _token,
    offset: offset,
    limit: limit,
    filter: filter,
  ))
    r.itemUuid,
];

/// The page of [filter] and its count as the list reads them, every emission
/// from now on.
({List<List<String>> pages, List<int> counts, void Function() stop}) _watch(
  UploadFilter filter, {
  int limit = 100,
}) {
  final pages = <List<String>>[];
  final counts = <int>[];
  final page = _reads
      .watchPage(offset: 0, limit: limit, filter: filter)
      .listen((rows) => pages.add([for (final r in rows) r.itemUuid]));
  final count = _reads.watchRowCount(filter: filter).listen(counts.add);
  return (
    pages: pages,
    counts: counts,
    stop: () {
      unawaited(page.cancel());
      unawaited(count.cancel());
    },
  );
}

/// Every stored column of every row, by item.
Future<Map<String, Map<String, Object?>>> _stored() async => {
  for (final r in await _db.customSelect('SELECT * FROM upload_intents').get())
    r.read<String>('item_uuid'): r.data,
};

/// The steps SQLite takes for [sql], whose one variable is the sign-in.
Future<List<String>> _plan(String sql) async => [
  for (final r
      in await _db
          .customSelect(
            'EXPLAIN QUERY PLAN $sql',
            variables: [Variable<String>(_token)],
          )
          .get())
    r.read<String>('detail'),
];

/// Reads of the uploads, all from an index alone.
void _expectIndexesAlone(List<String> details) => expect(
  details.where((d) => d.contains(' upload_intents')),
  allOf(isNotEmpty, everyElement(contains('COVERING INDEX'))),
);

void main() {
  setUp(() async {
    _counter = RowCounter(where: (sql) => sql.contains('upload_intents'));
    _db = testDatabase(interceptor: _counter);
    _token = await seedTestBinding(_db, reconciled: true);
    final binding = ServerBindingRepository(_db);
    _store = UploadIntentStore(db: _db, binding: binding, clock: FakeClock());
    _reads = UploadsListReads(_store, binding);
  });
  _membershipTests();
  _orderTests();
  _liveTests();
  _dismissTests();
  _dismissedRecordTests();
  _costTests();
  _dismissedCostTests();
}

void _membershipTests() {
  test('each chip lists exactly its rows and counts as many, for every state '
      'with every error code, run and digest', () async {
    await _run('r-wait', 'needs_folder');
    await _run('r-send', 'sending');
    final expected = {for (final f in UploadFilter.values) f: <String>{}};
    final rows = [
      for (final state in [...chipOfState.keys, 'teleporting'])
        for (final code in [null, 'upload_library_changed', 'upload_too_large'])
          for (final run in [null, 'r-wait', 'r-send'])
            for (final sha256 in [null, 'aa']) (state, code, run, sha256),
    ];
    for (final (state, code, run, sha256) in rows) {
      final item = '$state $code $run $sha256';
      await _row(
        item,
        state,
        batch: 'b-$run',
        code: code,
        sha256: sha256,
        run: run,
      );
      final under = switch ((state, code, run)) {
        ('review_ready', 'upload_library_changed', _) => UploadFilter.failed,
        ('needs_reselect' || 'transferring', _, 'r-wait') =>
          UploadFilter.waiting,
        _ => chipOfState[state] ?? UploadFilter.all,
      };
      expected[UploadFilter.all]!.add(item);
      expected[under]!.add(item);
    }
    await _row('zip-file', 'failed', parent: 'expanded null null null');
    await _row('stranger', 'failed', binding: 'another-sign-in');

    for (final filter in UploadFilter.values) {
      final listed = await _page(filter, limit: 1000);
      expect(listed.toSet(), expected[filter], reason: filter.name);
      expect(
        await _reads.watchRowCount(filter: filter).first,
        listed.length,
        reason: filter.name,
      );
    }
  });

  test('a file without a run of its own waits with the batch of a run that '
      'waits for its folder', () async {
    await _run('r-wait', 'needs_folder');
    await _row('picked', 'needs_reselect', batch: 'b-w', run: 'r-wait');
    await _row('adopted', 'needs_reselect', batch: 'b-w', index: 1);
    await _row('elsewhere', 'needs_reselect', batch: 'b-x');

    expect(await _page(UploadFilter.waiting), ['picked', 'adopted']);
    expect(await _page(UploadFilter.failed), ['elsewhere']);
  });
}

void _orderTests() {
  test('a filtered list of 250 rows has full pages, in the order of the whole '
      'list', () async {
    // Time, then batch, then place in the batch, then item. Rows come in pairs
    // of one place, whose items run against the order they were stored in; two
    // pairs of every four rows failed.
    await seedIntentSequence(
      _db,
      500,
      projection:
          "printf('%03d', 999 - k), 'b-' || (k % 20 / 10), k % 10 / 2, 'f', "
          "CASE WHEN k % 4 < 2 THEN 'failed' ELSE 'imported' END, ?2, "
          '1000 + k / 20, 1, NULL, NULL, NULL, NULL',
      variables: [Variable<String>(_token)],
    );
    final failed = [
      for (var k = 0; k < 500; k += 4) ...['${998 - k}', '${999 - k}'],
    ];

    Future<List<String>> at(int offset) =>
        _page(UploadFilter.failed, offset: offset);
    expect(await at(0), failed.sublist(0, 100));
    expect(await at(100), failed.sublist(100, 200));
    expect(await at(200), failed.sublist(200));
  });
}

void _liveTests() {
  testWidgets('a row that changes state leaves or enters the filtered page and '
      'its count by itself, and the page stays full', (tester) async {
    for (final (i, state) in [
      'failed',
      'imported',
      'failed',
      'failed',
      'failed',
    ].indexed) {
      await _row('i-$i', state, index: i);
    }
    final failed = _watch(UploadFilter.failed, limit: 3);
    await tester.pump();
    expect(failed.pages.last, ['i-0', 'i-2', 'i-3']);
    expect(failed.counts.last, 4);

    await _setState('i-2', 'validating');
    await tester.pump(UploadIntentStore.countGap);
    expect(failed.pages.last, ['i-0', 'i-3', 'i-4']);
    expect(failed.counts.last, 3);

    await _setState('i-1', 'failed');
    await tester.pump(UploadIntentStore.countGap);
    expect(failed.pages.last, ['i-0', 'i-1', 'i-3']);
    expect(failed.counts.last, 4);

    failed.stop();
    await tester.pump();
  });

  testWidgets('a run that gets its folder moves its files to pick again from '
      'Waiting to Failed', (tester) async {
    await _run('r-wait', 'needs_folder');
    await _row('i-1', 'needs_reselect', run: 'r-wait');
    final waiting = _watch(UploadFilter.waiting);
    final failed = _watch(UploadFilter.failed);
    await tester.pump();
    expect(
      [waiting.pages.last, waiting.counts.last],
      [
        ['i-1'],
        1,
      ],
    );
    expect([failed.pages.last, failed.counts.last], [isEmpty, 0]);

    await _db
        .update(_db.uploadRuns)
        .write(const UploadRunsCompanion(state: Value('sending')));
    await tester.pump(UploadIntentStore.countGap);
    expect([waiting.pages.last, waiting.counts.last], [isEmpty, 0]);
    expect(
      [failed.pages.last, failed.counts.last],
      [
        ['i-1'],
        1,
      ],
    );

    waiting.stop();
    failed.stop();
    await tester.pump();
  });
}

void _dismissTests() {
  test('a dismissed file is under no chip and in no count, while its run and '
      'its batch count it as before', () async {
    for (final (i, (item, state)) in [
      ('gone-1', 'imported'),
      ('left-1', 'imported'),
      ('gone-2', 'cancelled'),
      ('left-2', 'failed'),
      ('gone-3', 'duplicate'),
    ].indexed) {
      await _row(item, state, index: i, run: 'r-1');
    }

    for (final item in ['gone-1', 'gone-2', 'gone-3']) {
      await _store.dismiss(_token, item);
    }

    const listed = {
      UploadFilter.all: ['left-1', 'left-2'],
      UploadFilter.failed: ['left-2'],
      UploadFilter.done: ['left-1'],
    };
    for (final filter in UploadFilter.values) {
      final rows = listed[filter] ?? const [];
      expect(await _page(filter), rows, reason: filter.name);
      expect(
        await _reads.watchRowCount(filter: filter).first,
        rows.length,
        reason: filter.name,
      );
    }
    expect(await _page(UploadFilter.all, offset: 1), ['left-2']);
    const all = {'imported': 2, 'cancelled': 1, 'failed': 1, 'duplicate': 1};
    expect(await _store.runCounts(_token), {
      'r-1': all.map((state, n) => MapEntry(UploadItemState.of(state), n)),
    });
    expect(await _store.batchCounts(_token, 'b-1'), all);
  });

  testWidgets('a dismissed file leaves an open list by itself, and the page '
      'stays full', (tester) async {
    for (var i = 0; i < 4; i++) {
      await _row('i-$i', 'imported', index: i);
    }
    final all = _watch(UploadFilter.all, limit: 2);
    final done = _watch(UploadFilter.done, limit: 2);
    await tester.pump();

    // The write is a transaction, which needs real turns to end.
    await tester.runAsync(() => _store.dismiss(_token, 'i-0'));
    await tester.pump(UploadIntentStore.countGap);
    all.stop();
    done.stop();
    // Ending a watched query leaves a timer that is due at once.
    await tester.pump(UploadIntentStore.countGap);

    for (final list in [all, done]) {
      expect(list.pages, [
        ['i-0', 'i-1'],
        ['i-1', 'i-2'],
      ]);
      expect(list.counts, [4, 3]);
    }
  });
}

void _dismissedRecordTests() {
  test('only a file that is imported, already on the server, cancelled or '
      'expired can be dismissed', () async {
    final items = [...chipOfState.keys, 'teleporting'];
    for (final state in items) {
      await _row(state, state);
    }
    await _row('zip-file', 'imported', parent: 'expanded');
    await _row('stranger', 'imported', binding: 'another-sign-in');

    for (final item in [...items, 'zip-file', 'stranger']) {
      await _store.dismiss(_token, item);
    }

    expect([
      for (final MapEntry(:key, :value) in (await _stored()).entries)
        if (value['dismissed'] == 1) key,
    ], unorderedEquals(['imported', 'duplicate', 'cancelled', 'expired']));
  });

  test('a dismissal changes nothing but its mark; a second one and one of a '
      'file that is gone change nothing', () async {
    await _row('i-1', 'imported', run: 'r-1', sha256: 'aa');
    await _row('i-2', 'imported', run: 'r-1', index: 1);
    final before = await _stored();

    await _store.dismiss(_token, 'i-1');
    final marked = {
      ...before,
      'i-1': {...before['i-1']!, 'dismissed': 1},
    };
    expect(await _stored(), marked);

    await _store.dismiss(_token, 'i-1');
    await _store.dismiss(_token, 'i-gone');
    expect(await _stored(), marked);
  });

  test(
    'the clean-up takes a dismissed record at the age of any other',
    () async {
      for (final (item, updatedAt) in [
        ('old', 99),
        ('old-dismissed', 99),
        ('young', 100),
        ('young-dismissed', 100),
      ]) {
        await _row(item, 'imported', updatedAt: updatedAt);
      }
      await _store.dismiss(_token, 'old-dismissed');
      await _store.dismiss(_token, 'young-dismissed');

      await _store.pruneEnded(_token, updatedBeforeMs: 100);

      expect((await _stored()).keys, ['young', 'young-dismissed']);
    },
  );
}

void _costTests() {
  test('a chip that fits 3 of 5,000 rows finds them in the order index and '
      'takes only those 3 from the table', () async {
    await seedIntentSequence(
      _db,
      5000,
      projection:
          "printf('%04d', k), 'b-1', k, 'f', "
          "CASE WHEN k IN (7, 2500, 4999) THEN 'failed' ELSE 'imported' END, "
          '?2, 1, 1, NULL, NULL, NULL, NULL',
      variables: [Variable<String>(_token)],
    );

    _counter.counting = true;
    expect(await _page(UploadFilter.failed), ['0007', '2500', '4999']);
    _counter.counting = false;
    expect(_counter.rows, 3);

    final sql = _counter.statements.single;
    final details = await _plan(sql);
    expect(details.first, contains('INDEX idx_upload_intents_order ('));
    expect(details, everyElement(isNot(contains('TEMP B-TREE'))));
    // Asked for the item alone, which the index holds, the same statement
    // never opens the table: the filter and the order need nothing else, nor
    // does the search for the files that wait for their folder.
    expect(sql, startsWith('SELECT * FROM'));
    _expectIndexesAlone(await _plan(sql.replaceFirst('*', 'item_uuid')));
  });

  test('the counts the chips add up read no row, also with files that wait for '
      'their folder', () async {
    await _run('r-wait', 'needs_folder');
    await _row('i-1', 'needs_reselect', run: 'r-wait');
    await _row('i-2', 'failed', batch: 'b-2');

    _counter.counting = true;
    expect(await _reads.watchRowCount(filter: UploadFilter.failed).first, 1);
    _counter.counting = false;
    _expectIndexesAlone(await _plan(_counter.statements.single));
  });

  testWidgets('a filtered page is read again at most once per gap, however '
      'many writes come, and ends on the final rows', (tester) async {
    for (var i = 0; i < 100; i++) {
      await _row('i-$i', 'transferring', index: i);
    }
    _counter.counting = true;
    final pages = <int>[];
    final sub = _store
        .watchPage(
          _token,
          offset: 0,
          limit: 100,
          filter: UploadFilter.uploading,
        )
        .listen((rows) => pages.add(rows.length));
    await tester.pump();
    for (var i = 0; i < 99; i++) {
      await _setState('i-$i', 'imported');
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(_counter.statements, hasLength(1), reason: 'the gap is not over');
    await tester.pump(UploadIntentStore.countGap);
    expect(_counter.statements, hasLength(2));
    expect(pages, [100, 1]);

    unawaited(sub.cancel());
    await tester.pump();
  });
}

void _dismissedCostTests() {
  const listedRows =
      '(local_binding_id=? AND parent_item_uuid=? AND dismissed=?)';

  test('a list whose rows are nearly all dismissed goes straight to those '
      'left, and it and its counts read an index alone', () async {
    await seedIntentSequence(
      _db,
      5000,
      projection:
          "printf('%04d', k), 'b-1', k, 'f', 'imported', ?2, 1, 1, "
          'NULL, NULL, NULL, NULL',
      variables: [Variable<String>(_token)],
    );
    await _db.customStatement(
      'UPDATE upload_intents SET dismissed = 1 '
      'WHERE selection_index NOT IN (7, 2500, 4999)',
    );

    _counter.counting = true;
    expect(await _page(UploadFilter.all), ['0007', '2500', '4999']);
    expect(_counter.rows, 3);
    final page = _counter.statements.single;
    _counter.reset();
    expect(await _reads.watchRowCount().first, 3);
    _counter.counting = false;

    final listed = await _plan(page);
    expect(listed.first, endsWith('idx_upload_intents_order $listedRows'));
    expect(listed, everyElement(isNot(contains('TEMP B-TREE'))));
    _expectIndexesAlone(await _plan(page.replaceFirst('*', 'item_uuid')));
    final counted = await _plan(_counter.statements.single);
    expect(counted.first, endsWith('idx_upload_intents_order $listedRows'));
    _expectIndexesAlone(counted);
  });
}
