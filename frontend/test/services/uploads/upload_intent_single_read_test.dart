// An action on one upload item reads that one
// intent by its key, with the sign-in in the WHERE, not every intent of the
// sign-in. With 100 intents stored, Cancel and the review's draft read
// one row; a row of another sign-in is still never acted on.
import 'package:drift/drift.dart' show QueryExecutor, Value;
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart'
    show UploadItem, UploadItemPage;
import 'package:frontend/models/metadata_edit.dart' show MetadataEdit;
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart'
    show UploadIntentMissing;

import '../../helpers/fake_uploads_api.dart'
    show FakeReviewTransport, apiError, itemJson;
import '../../helpers/query_probes.dart' show RowCounter;
import '../../helpers/server_binding.dart' show verifyGate;
import '../../helpers/upload_intent_record.dart' show newIntent;
import '../../helpers/upload_manager_harness.dart';

/// Counts the rows SELECTs on `upload_intents` return while [counting].
class _IntentRowCounter extends RowCounter {
  _IntentRowCounter() : super(where: (sql) => sql.contains('upload_intents'));

  bool recording = false;

  /// Every SELECT on `upload_intents` while [recording]: its row count.
  final reads = <int>[];

  /// How many reads were recorded when the first item page was asked for.
  int? readsAtFirstItemPage;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final result = await super.runSelect(executor, statement, args);
    if (recording && statement.contains('upload_intents')) {
      reads.add(result.length);
    }
    return result;
  }
}

/// The source of [uuid]: a three-byte file under `/music`.
UploadSourceDescriptor _threeBytes(String uuid) => UploadSourceDescriptor(
  path: '/music/$uuid.flac',
  length: 3,
  sha256: 'ab' * 32,
  mtimeMs: null,
);

void main() {
  late UploadHarness h;
  late _IntentRowCounter counter;

  /// A harness of the case's own, over a fresh counter; it is disposed after
  /// the case. A visibility notifier the case owns is disposed after it.
  Future<void> harness({
    UploadReviewTransport? review,
    ValueListenable<bool>? visible,
  }) async {
    counter = _IntentRowCounter();
    h = await UploadHarness.create(
      interceptor: counter,
      review: review,
      visible: visible,
    );
    addTearDown(h.dispose);
  }

  /// [count] intents of [h]'s sign-in in [state], of [batch] and [runId].
  Future<void> insertMany(
    int count, {
    required String prefix,
    required String batch,
    required String state,
    String? runId,
  }) => h.db.batch((b) {
    for (var i = 0; i < count; i++) {
      b.insert(
        h.db.uploadIntents,
        UploadIntentsCompanion.insert(
          itemUuid: '$prefix-$i',
          batchUuid: batch,
          selectionIndex: i,
          displayName: '$prefix-$i.flac',
          lastState: state,
          localBindingId: h.token,
          createdAt: 1,
          updatedAt: 1,
          runId: Value(runId),
        ),
      );
    }
  });

  /// Intents `i-0` through `i-99` of [h]'s sign-in, allocated.
  Future<void> insertHundred() => h.store.insertAll(h.token, [
    for (var i = 0; i < 100; i++)
      newIntent('i-$i', descriptor: _threeBytes('i-$i')),
  ], state: .allocated);

  /// Verifies [h]'s gate: a measured pass never waits for it.
  Future<void> verify() =>
      verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);

  test("Cancel on one item of 100 reads that item's row twice (before "
      "and after its write) and no other row", () async {
    await harness();
    h.offline = true; // no pass reads anything
    await insertHundred();
    // The pruning pass at start reads the ids the intents reference; it
    // has ended before the Cancel is counted (the harness waits for it).
    counter.counting = true;
    try {
      await h.manager.cancel('i-50');
    } finally {
      counter.counting = false;
    }
    // The read before the write and the read-back after it (the read-back
    // decides whether the file stays marked as cancel-requested).
    expect(counter.rows, 2);
    expect((await h.states())['i-50'], 'cancelling');
    expect((await h.states())['i-49'], 'allocated');
  });

  test("the review's draft of one item of 100 reads one intent row", () async {
    await harness();
    h.offline = true; // no pass reads anything
    await insertHundred();
    await h.store.update(h.token, [
      'i-50',
    ], draftJson: const Value('{"v":1,"edits":{"title":"x"}}'));
    final review = UploadReview(
      api: h.api,
      intents: h.store,
      binding: h.binding,
      manager: h.manager,
      decisions: UploadDuplicateDecisions(),
    );
    counter.counting = true;
    final MetadataEdit draft;
    try {
      draft = await review.draftOf('i-50');
    } finally {
      counter.counting = false;
    }
    expect(counter.rows, 1);
    expect(draft.values, {'title': 'x'});
  });

  /// A row of another sign-in, with a draft.
  Future<void> insertOther() => h.db
      .into(h.db.uploadIntents)
      .insert(
        UploadIntentsCompanion.insert(
          itemUuid: 'other-1',
          batchUuid: 'b-2',
          selectionIndex: 0,
          displayName: 'other-1.flac',
          lastState: 'review_ready',
          draftJson: const Value('{"v":1,"edits":{"title":"x"}}'),
          localBindingId: 'another-sign-in',
          createdAt: 1,
          updatedAt: 1,
        ),
      );

  test('Cancel writes nothing to a row of another sign-in', () async {
    await harness();
    h.offline = true; // no pass reads anything
    await insertOther();
    // To this sign-in the row is no record: the cancel is refused.
    await expectLater(
      h.manager.cancel('other-1'),
      throwsA(isA<UploadIntentMissing>()),
    );
    final row = await h.db
        .customSelect(
          "SELECT last_state, updated_at FROM upload_intents "
          "WHERE item_uuid = 'other-1'",
        )
        .getSingle();
    expect(row.data, {'last_state': 'review_ready', 'updated_at': 1});
  });

  test("the review never shows the draft of another sign-in's row", () async {
    await harness();
    h.offline = true; // no pass reads anything
    await insertOther();
    final review = UploadReview(
      api: h.api,
      intents: h.store,
      binding: h.binding,
      manager: h.manager,
      decisions: UploadDuplicateDecisions(),
    );
    expect((await review.draftOf('other-1')).isEmpty, isTrue);
  });

  test('a pass over 310 intents, ten of them to allocate, reads about ten '
      'rows and not every intent of the sign-in', () async {
    await harness();
    // The files of the sign-in that are all done: nothing is left to do.
    await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
    await h.store.insertAll(h.token, [
      for (var i = 0; i < 10; i++)
        newIntent('new-$i', batch: 'b-new', descriptor: _threeBytes('new-$i')),
    ], state: .allocating);
    // The first allocation is answered with a 401, which ends the pass
    // before any step that reads more.
    h.api.onAllocate = (_) async =>
        throw apiError(401, 'auth_required', retryable: false);
    await verify();

    counter
      ..rows = 0
      ..counting = true;
    try {
      h.manager.start();
      await h.manager.idle();
    } finally {
      counter.counting = false;
    }

    expect(h.api.allocations, hasLength(1));
    // Each waiting row is read once to find its batch and once with it.
    expect(counter.rows, lessThanOrEqualTo(2 * 10 + 5));
    expect(counter.rows, greaterThanOrEqualTo(10));
  });

  test(
    'the review-action step over 310 intents, ten of them with a review '
    'to send, reads about ten rows and not every intent of the sign-in',
    () async {
      // Every review is answered with a 401, which ends the pass right after
      // the step.
      final transport = FakeReviewTransport(
        answer: (kind, itemUuid) async =>
            throw apiError(401, 'auth_required', retryable: false),
      );
      await harness(review: transport);
      h.offline = true;
      await h.store.insertAll(h.token, [
        for (var i = 0; i < 10; i++)
          newIntent('i-$i', descriptor: _threeBytes('i-$i')),
      ], state: .reviewReady);
      await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
      for (var i = 0; i < 10; i++) {
        await h.manager.submitReviewAction(
          'i-$i',
          ReviewActionKind.commit,
          reviewVersion: 1,
          body: const {'edits': <String, Object?>{}},
        );
      }
      // The passes the submissions asked for end at the offline check.
      await h.manager.idle();
      h.offline = false;
      await verify();

      // The reviews to send are owed already: the pass asked for now sends
      // them.
      counter.recording = true;
      try {
        h.manager.request('review', bypassBackoff: true);
        await h.manager.idle();
      } finally {
        counter.recording = false;
      }

      expect(transport.sent, isNotEmpty);
      // The pass reads the states it allocates, the cancel step reads the
      // sign-in once, and then the review-action step reads: only its reads
      // are bounded here.
      expect(counter.reads.first, 0);
      expect(counter.reads.length, greaterThanOrEqualTo(3));
      final review = counter.reads.skip(2).fold(0, (a, b) => a + b);
      expect(review, greaterThanOrEqualTo(10));
      expect(review, lessThanOrEqualTo(10 + 5));
    },
  );

  test('the status reader over 310 intents, ten of them being polled, '
      'reads about ten rows and not every intent of the sign-in', () async {
    final visible = ValueNotifier(false);
    addTearDown(visible.dispose);
    await harness(visible: visible);
    await h.store.insertAll(h.token, [
      for (var i = 0; i < 10; i++)
        newIntent('i-$i', batch: 'b-new', descriptor: _threeBytes('i-$i')),
    ], state: .validating);
    await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
    h.api.onListItems = (batch, after) async {
      if (counter.recording) {
        counter.readsAtFirstItemPage ??= counter.reads.length;
      }
      return UploadItemPage.fromJson({
        'items': <dynamic>[],
        'next_after': null,
      });
    };
    await verify();
    // Entering the page lists the server's work once: not what is measured.
    visible.value = true;
    await h.manager.idle();

    counter.recording = true;
    try {
      h.manager.request('poll', bypassBackoff: true);
      await h.manager.idle();
    } finally {
      counter.recording = false;
    }

    // The pass reads the states it allocates, the cancel step reads the
    // sign-in once, the review-action step reads its own states, and then
    // the status reader reads, before its first item page: only the reads
    // from the review-action step to there are bounded here.
    final end = counter.readsAtFirstItemPage;
    expect(end, isNotNull, reason: 'the batch of the polled rows was read');
    expect(counter.reads.length, greaterThanOrEqualTo(3));
    final read = counter.reads.sublist(2, end).fold(0, (a, b) => a + b);
    expect(read, greaterThanOrEqualTo(10));
    expect(read, lessThanOrEqualTo(10 + 5));
  });

  test(
    'the own-commit follower over 310 intents, ten of them committing, '
    'reads about ten rows at a time and not every intent of the sign-in',
    () async {
      await harness();
      await h.store.insertAll(h.token, [
        for (var i = 0; i < 10; i++)
          newIntent('i-$i', batch: 'b-new', descriptor: _threeBytes('i-$i')),
      ], state: .committing);
      await h.store.update(h.token, [
        for (var i = 0; i < 10; i++) 'i-$i',
      ], operationUuid: const Value('op-commit'));
      await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
      h.api.onListItems = (batch, after) async {
        if (counter.recording) {
          counter.readsAtFirstItemPage ??= counter.reads.length;
        }
        return UploadItemPage.fromJson({
          'items': <dynamic>[],
          'next_after': null,
        });
      };
      await verify();

      counter.recording = true;
      try {
        h.manager.request('poll', bypassBackoff: true);
        await h.manager.idle();
      } finally {
        counter.recording = false;
      }

      // The pass reads the states it allocates and the sign-in once for the
      // cancel step; after those, every read up to the first item page (the
      // review-action step, the follower, the status poll it starts) is of
      // the states it acts on, about ten rows each.
      final end = counter.readsAtFirstItemPage;
      expect(end, isNotNull, reason: 'the followed batch was read');
      final reads = counter.reads.sublist(3, end);
      expect(reads.length, greaterThanOrEqualTo(2));
      expect(reads.reduce((a, b) => a > b ? a : b), lessThanOrEqualTo(10 + 5));
      expect(reads.reduce((a, b) => a > b ? a : b), greaterThanOrEqualTo(10));
    },
  );

  test('the cancel step over 310 intents, ten of them to cancel, reads about '
      'ten rows at a time and not every intent of the sign-in', () async {
    await harness();
    // Files taken from the server (no source file was picked here), so
    // their cancel needs no allocation first.
    await insertMany(10, prefix: 'c', batch: 'b-cancel', state: 'cancelling');
    await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
    // The first cancel is answered with a 401, which ends the pass right
    // in the step.
    h.api.onCancel = (_) async =>
        throw apiError(401, 'auth_required', retryable: false);
    await verify();

    counter.recording = true;
    try {
      h.manager.start();
      await h.manager.idle();
    } finally {
      counter.recording = false;
    }

    expect(h.api.calls.where((c) => c.startsWith('cancelItem')), isNotEmpty);
    expect(counter.reads, isNotEmpty);
    final most = counter.reads.reduce((a, b) => a > b ? a : b);
    expect(most, greaterThanOrEqualTo(10));
    expect(most, lessThanOrEqualTo(10 + 5));
  });

  test(
    'the transfer dispatcher over 310 intents, ten of them waiting for '
    'their bytes, reads about ten rows and not every intent of the sign-in',
    () async {
      await harness();
      // Adopted rows (no digest, so the bytes are not on this device): the
      // dispatcher turns them into on_other_device and starts no transfer.
      await insertMany(10, prefix: 'a', batch: 'b-adopted', state: 'allocated');
      await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
      await verify();

      counter
        ..rows = 0
        ..counting = true;
      try {
        h.manager.start();
        await h.manager.idle();
      } finally {
        counter.counting = false;
      }

      expect((await h.states())['a-3'], 'on_other_device');
      expect(counter.rows, greaterThanOrEqualTo(10));
      expect(counter.rows, lessThanOrEqualTo(10 + 5));
    },
  );

  test('a pass over a sending run of 300 intents settles the run without '
      'reading its intent rows, and the run is done once its last intent '
      'ends', () async {
    await harness();
    final run = await h.runs.create(
      h.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
    );
    await h.runs.update(h.token, run.runId, state: 'sending');
    await insertMany(
      299,
      prefix: 'done',
      batch: 'b-run',
      state: 'imported',
      runId: run.runId,
    );
    // The one file left is held for review: the run stays sending.
    await insertMany(
      1,
      prefix: 'held',
      batch: 'b-run',
      state: 'review_ready',
      runId: run.runId,
    );
    h.api.onListItems = (batch, after) async =>
        UploadItemPage.fromJson({'items': <dynamic>[], 'next_after': null});
    Future<String> runState() async =>
        (await h.runs.forBinding(h.token)).single.state;
    await verify();

    counter
      ..rows = 0
      ..counting = true;
    try {
      h.manager.start();
      await h.manager.idle();
    } finally {
      counter.counting = false;
    }
    expect(await runState(), 'sending');
    expect(counter.rows, lessThanOrEqualTo(10));

    await h.store.update(h.token, [
      'held-0',
    ], lastState: const Value('imported'));
    counter
      ..rows = 0
      ..counting = true;
    try {
      h.manager.request('poll', bypassBackoff: true);
      await h.manager.idle();
    } finally {
      counter.counting = false;
    }
    expect(await runState(), 'done');
    expect(counter.rows, lessThanOrEqualTo(10));
  });

  test('the page turning visible over 303 intents reads only the failed '
      'rows it compares with the listing', () async {
    final visible = ValueNotifier(false);
    addTearDown(visible.dispose);
    await harness(visible: visible);
    await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
    await insertMany(3, prefix: 'f', batch: 'b-gone', state: 'failed');
    h.api.onListItems = (batch, after) async =>
        UploadItemPage.fromJson({'items': <dynamic>[], 'next_after': null});
    await verify();

    counter.recording = true;
    try {
      visible.value = true;
      await h.manager.idle();
    } finally {
      counter.recording = false;
    }

    expect(h.api.calls, contains('listBatches'));
    expect(counter.reads, isNotEmpty);
    expect(counter.reads.reduce((a, b) => a > b ? a : b), 3);
  });

  test('adopting a listed page over 301 intents, ten items listed, reads '
      'about ten rows and not every intent of the sign-in', () async {
    await harness();
    // The ZIP picked here, then the finished files of the sign-in.
    await h.store.insertAll(h.token, [
      newIntent('i-5', descriptor: _threeBytes('i-5')),
    ], state: .allocated);
    await insertMany(300, prefix: 'done', batch: 'b-done', state: 'imported');
    UploadItem listed(String uuid, {String? parent}) => UploadItem.fromJson({
      ...itemJson(
        uuid,
        batchUuid: 'b-1',
        state: 'validating',
        filename: '$uuid.flac',
      ),
      'parent_item_uuid': parent,
    });
    // Ten children of a ZIP picked here, then ten top-level items of
    // another device.
    final children = [
      for (var i = 0; i < 10; i++) listed('c-$i', parent: 'i-5'),
    ];
    final others = [for (var i = 0; i < 10; i++) listed('o-$i')];

    counter
      ..rows = 0
      ..counting = true;
    try {
      await h.store.adoptListedItems(h.token, children);
      await h.store.adoptListedItems(h.token, others);
    } finally {
      counter.counting = false;
    }

    final states = await h.states();
    expect(states['c-3'], 'validating');
    expect(states['o-3'], 'validating');
    // Each call reads the rows of the listed items and their parents.
    expect(counter.rows, lessThanOrEqualTo(10 + 5));
  });
}
