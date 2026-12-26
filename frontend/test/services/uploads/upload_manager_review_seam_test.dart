// The seam for review actions: allocation, PUT content, commit and
// resolve-duplicate all go through the shared DurableSubmission helper (commit
// / resolve-duplicate: a new operation id only for a deliberately changed
// request, e.g. a new review version). The transport is an interface (the HTTP
// transport by default, a fake in these tests); the manager freezes the request
// with one operation id per review version, sends it through the runner, and
// resolves a lost answer by the item's status first.
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_draft_codec.dart';
import 'package:frontend/services/uploads/upload_record_pruner.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_types.dart'
    show UploadIntentMissing;

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

class _FakeReview implements UploadReviewTransport {
  final sent = <(ReviewActionKind, String, Map<String, dynamic>)>[];
  Future<Map<String, dynamic>> Function(String item) answer = (item) async =>
      itemJson(item, state: 'committing', reviewVersion: 1);

  @override
  Future<Map<String, dynamic>> send(
    ReviewActionKind kind,
    String itemUuid,
    String frozenBodyJson, {
    Future<void>? abortTrigger,
  }) {
    sent.add((
      kind,
      itemUuid,
      jsonDecode(frozenBodyJson) as Map<String, dynamic>,
    ));
    return answer(itemUuid);
  }
}

void main() {
  late UploadHarness h;
  late _FakeReview review;

  setUp(() async {
    review = _FakeReview();
    h = await UploadHarness.create(review: review);
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'review_ready');
    await h.pump();
  });
  tearDown(() => h.dispose());

  Future<Map<String, Object?>> intent() async =>
      (await h.db
              .customSelect(
                "SELECT operation_uuid, review_generation, last_state "
                "FROM upload_intents WHERE item_uuid = 'u-2'",
              )
              .getSingle())
          .data;

  test('a commit is frozen with an operation id for its review version and '
      'sent once', () async {
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: {
        'base_review_version': 1,
        'edits': <dynamic, dynamic>{},
        'write_tags': false,
      },
    );
    await h.pump();

    expect(review.sent, hasLength(1));
    final (kind, item, body) = review.sent.single;
    expect(kind, ReviewActionKind.commit);
    expect(item, 'u-2');
    final row = await intent();
    expect(body['operation_uuid'], row['operation_uuid']);
    expect(body['base_review_version'], 1);
    expect(row['review_generation'], 1);
    expect(row['last_state'], 'committing');
    final sub = (await h.submissions()).firstWhere(
      (s) => s['operation_uuid'] == row['operation_uuid'],
    );
    expect(sub['kind'], 'upload_commit');
    expect(sub['state'], 'accepted');
  });

  test('a review action for an item this device has no record of is refused '
      'to the caller: nothing is frozen or sent', () async {
    // The server's item is a child of a parent this device does not hold:
    // adoption skips it, so the refusal stays.
    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(
        item,
        state: 'review_ready',
        reviewVersion: 1,
        parentItemUuid: 'unknown-parent',
      ),
    );
    final before = await h.submissions();
    for (final kind in ReviewActionKind.values) {
      await expectLater(
        h.manager.submitReviewAction(
          'no-such-item',
          kind,
          reviewVersion: 1,
          body: {
            'base_review_version': 1,
            'edits': <dynamic, dynamic>{},
            'write_tags': false,
          },
        ),
        throwsA(isA<UploadIntentMissing>()),
      );
    }
    await h.pump();
    expect(await h.submissions(), before);
    expect(review.sent, isEmpty);
  });

  final plainBody = {
    'base_review_version': 1,
    'edits': <dynamic, dynamic>{},
    'write_tags': false,
  };

  test('a review action for an item of another device adopts it first and '
      'then sends', () async {
    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(item, state: 'review_ready', reviewVersion: 1),
    );

    await h.manager.submitReviewAction(
      'other-1',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: plainBody,
    );
    await h.pump();

    expect(h.api.calls, contains('getItem other-1'));
    expect(review.sent, hasLength(1));
    expect(review.sent.single.$1, ReviewActionKind.commit);
    expect(review.sent.single.$2, 'other-1');
    final row = await h.db
        .customSelect(
          "SELECT last_state FROM upload_intents WHERE item_uuid = 'other-1'",
        )
        .getSingle();
    expect(row.data['last_state'], 'committing');
  });

  test('an item that cannot be read fails with its cause: nothing is '
      'frozen or sent', () async {
    final before = await h.submissions();
    h.api.onGetItem = (item) async =>
        throw NetworkException('lost', attemptsMade: 1);
    await expectLater(
      h.manager.submitReviewAction(
        'other-1',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: plainBody,
      ),
      throwsA(isA<NetworkException>()),
    );
    h.api.onGetItem = (item) async =>
        throw apiError(503, 'server_busy', retryable: true);
    await expectLater(
      h.manager.submitReviewAction(
        'other-1',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: plainBody,
      ),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 503)),
    );
    await h.pump();
    expect(await h.submissions(), before);
    expect(review.sent, isEmpty);
  });

  test('an item the server no longer has (404 upload_item_not_found) is '
      'refused as not in this device\'s list', () async {
    h.api.onGetItem = (item) async =>
        throw apiError(404, 'upload_item_not_found', retryable: false);
    await expectLater(
      h.manager.submitReviewAction(
        'gone-1',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: plainBody,
      ),
      throwsA(isA<UploadIntentMissing>()),
    );
    await h.pump();
    expect(review.sent, isEmpty);
  });

  test('an item of another device in an ended state cannot be adopted and '
      'is refused', () async {
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'imported'));
    await expectLater(
      h.manager.submitReviewAction(
        'done-1',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: plainBody,
      ),
      throwsA(isA<UploadIntentMissing>()),
    );
    expect(review.sent, isEmpty);
  });

  test('a repeated tap of the same review version reuses the operation id; '
      'a new review version gets a new one', () async {
    review.answer = (_) async =>
        throw NetworkException('lost', attemptsMade: 1);
    final body = {
      'base_review_version': 1,
      'edits': <dynamic, dynamic>{},
      'write_tags': false,
    };
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: body,
    );
    await h.pump();
    final first = (await intent())['operation_uuid'];

    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(item, state: 'review_ready', reviewVersion: 1),
    );
    review.answer = (item) async =>
        itemJson(item, state: 'committing', reviewVersion: 1);
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: body,
    );
    await h.pump();
    expect((await intent())['operation_uuid'], first);
    expect(review.sent[1].$3['operation_uuid'], first);

    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 2,
      body: {
        'base_review_version': 2,
        'edits': <dynamic, dynamic>{},
        'write_tags': true,
      },
    );
    await h.pump();
    expect((await intent())['operation_uuid'], isNot(first));
    expect((await intent())['review_generation'], 2);
  });

  // The operation id is reused only for the same review version, also while the
  // old version's operation is still unresolved.
  test('a new review version mints a new operation id while the old one is '
      'still unresolved', () async {
    review.answer = (_) async =>
        throw NetworkException('lost', attemptsMade: 1);
    h.api.onGetItem = (_) async =>
        throw NetworkException('still lost', attemptsMade: 1);
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: {
        'base_review_version': 1,
        'edits': <dynamic, dynamic>{},
        'write_tags': false,
      },
    );
    await h.pump();
    final first = (await intent())['operation_uuid'] as String;
    final old = (await h.submissions()).firstWhere(
      (s) => s['operation_uuid'] == first,
    );
    expect(old['state'], isIn(['sent', 'ambiguous']));

    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 2,
      body: {
        'base_review_version': 2,
        'edits': <dynamic, dynamic>{},
        'write_tags': true,
      },
    );
    final row = await intent();
    expect(row['operation_uuid'], isNot(first));
    expect(row['review_generation'], 2);
    final frozen = (await h.submissions()).where(
      (s) => s['operation_uuid'] == row['operation_uuid'],
    );
    expect(frozen, hasLength(1));
  });

  test('a review action replaced by a newer review version before it was '
      'sent is settled, not sent, and later pruned', () async {
    Future<Map<String, Object?>?> find(String op) async =>
        (await h.submissions())
            .where((s) => s['operation_uuid'] == op)
            .firstOrNull;
    h.offline = true;
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: {
        'base_review_version': 1,
        'edits': <dynamic, dynamic>{},
        'write_tags': false,
      },
    );
    await h.pump();
    final first = (await intent())['operation_uuid'] as String;
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 2,
      body: {
        'base_review_version': 2,
        'edits': <dynamic, dynamic>{},
        'write_tags': true,
      },
    );
    await h.pump();
    final second = (await intent())['operation_uuid'] as String;
    expect(second, isNot(first));
    expect(review.sent, isEmpty);
    // Not yet sent: the current version's action stays prepared.
    expect((await find(second))!['state'], 'prepared');

    review.answer = (item) async =>
        itemJson(item, state: 'committing', reviewVersion: 2);
    h.offline = false;
    h.manager.request('online', bypassBackoff: true);
    await h.pump();

    expect([for (final s in review.sent) s.$3['operation_uuid']], [second]);
    expect((await find(first))!['state'], 'rejected');
    expect((await find(second))!['state'], 'accepted');

    h.clock.advance(uploadRetention + const Duration(days: 1));
    await UploadRecordPruner(
      intents: h.store,
      submissions: DurableSubmission(
        db: h.db,
        binding: h.binding,
        clock: h.clock,
      ),
      unfinishedDeletionJobs: () async => null,
      now: () => DateTime.fromMillisecondsSinceEpoch(h.clock.nowUtcMs()),
    ).runOnce(h.token);
    expect(await find(first), isNull);
    expect(await find(second), isNotNull, reason: 'the item still names it');
  });

  test('a lost answer the server acted on: the item status settles it and '
      'the action is not sent again', () async {
    review.answer = (_) async =>
        throw NetworkException('lost', attemptsMade: 1);
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: {'base_review_version': 1},
    );
    await h.pump();

    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(item, state: 'imported', reviewVersion: 1),
    );
    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();

    expect(review.sent, hasLength(1));
    expect((await intent())['last_state'], 'imported');
  });

  test('resolve-duplicate goes the same way under its own kind', () async {
    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.resolveDuplicate,
      reviewVersion: 1,
      body: {'expected_review_version': 1, 'existing_track_uuid': 't-1'},
    );
    await h.pump();
    expect(review.sent.single.$1, ReviewActionKind.resolveDuplicate);
    final op = (await intent())['operation_uuid'];
    final sub = (await h.submissions()).firstWhere(
      (s) => s['operation_uuid'] == op,
    );
    expect(sub['kind'], 'upload_resolve_duplicate');
  });

  test(
    'without a transport given, a review action goes to the uploads API',
    () async {
      final plain = await UploadHarness.create();
      addTearDown(plain.dispose);
      plain.feature = h.feature;
      await plain.verify();
      await plain.manager.addFiles([await plain.file('a.flac', 'abc')]);
      await plain.pump();
      plain.api.openPuts.single.complete(state: 'review_ready');
      await plain.pump();

      await plain.manager.submitReviewAction(
        'u-2',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: {
          'base_review_version': 1,
          'edits': <dynamic, dynamic>{},
          'write_tags': false,
        },
      );
      await plain.pump();

      expect(plain.api.calls, contains('commit u-2'));
      expect((await plain.states())['u-2'], 'committing');
    },
  );

  Future<Object?> commitReceipt(UploadHarness on) async => jsonDecode(
    (await on.db
            .customSelect(
              "SELECT receipt_json FROM durable_submissions "
              "WHERE kind = 'upload_commit'",
            )
            .getSingle())
        .read<String>('receipt_json'),
  );

  test('the stored receipt of a commit keeps only the item id, state and '
      'review version', () async {
    final plain = await UploadHarness.create();
    addTearDown(plain.dispose);
    plain.feature = h.feature;
    await plain.verify();
    await plain.manager.addFiles([await plain.file('a.flac', 'abc')]);
    await plain.pump();
    plain.api.openPuts.single.complete(state: 'review_ready');
    await plain.pump();
    plain.api.onCommit = (item, body) async => UploadItem.fromJson(
      itemJson(
        item,
        state: 'committing',
        reviewVersion: 1,
        error: {'code': 'some_code', 'message': 'a message from the server'},
      ),
    );

    await plain.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: {
        'base_review_version': 1,
        'edits': <dynamic, dynamic>{},
        'write_tags': false,
      },
    );
    await plain.pump();

    expect(await commitReceipt(plain), {
      'item_uuid': 'u-2',
      'state': 'committing',
      'review_version': 1,
    });
  });

  test(
    'a commit settled by the item status stores the same short receipt',
    () async {
      review.answer = (_) async =>
          throw NetworkException('lost', attemptsMade: 1);
      await h.manager.submitReviewAction(
        'u-2',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: {'base_review_version': 1},
      );
      await h.pump();

      h.api.onGetItem = (item) async => UploadItem.fromJson(
        itemJson(
          item,
          state: 'imported',
          reviewVersion: 1,
          error: {'code': 'some_code', 'message': 'a message from the server'},
        ),
      );
      h.clock.advance(const Duration(minutes: 1));
      h.timers.fire();
      await h.pump();

      expect(await commitReceipt(h), {
        'item_uuid': 'u-2',
        'state': 'imported',
        'review_version': 1,
      });
    },
  );

  test('a commit whose receipt was stored in the earlier shape (the whole '
      'item) is still read', () async {
    // The answer of an earlier launch settles the row after the pass listed
    // it and before the pass sends it: the pass reads the stored receipt and
    // asks the server nothing.
    h.afterUnresolvedListed = () async {
      h.afterUnresolvedListed = null;
      await h.db.customStatement(
        "UPDATE durable_submissions SET state = 'accepted', receipt_json = ? "
        "WHERE kind = 'upload_commit'",
        [
          jsonEncode(
            itemJson(
              'u-2',
              state: 'imported',
              reviewVersion: 1,
              error: {'code': 'some_code', 'message': 'a message'},
            ),
          ),
        ],
      );
    };
    final before = List.of(h.api.calls);

    await h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: {
        'base_review_version': 1,
        'edits': <dynamic, dynamic>{},
        'write_tags': false,
      },
    );
    await h.pump();

    expect((await intent())['last_state'], 'imported');
    expect(review.sent, isEmpty);
    expect(h.api.calls, before);
  });

  group('retryFailedImports', () {
    late Map<String, ({String batch, String? run})> where;

    /// Two more files in a run of their own, all three in `review_ready`.
    Future<void> addTwoMore() async {
      await h.manager.addFiles([
        await h.file('b.flac', 'abcd'),
        await h.file('c.flac', 'abcde'),
      ]);
      await h.pump();
      while (h.api.openPuts.isNotEmpty) {
        h.api.openPuts.first.complete(state: 'review_ready');
        await h.pump();
      }
      where = {
        for (final r
            in await h.db
                .customSelect(
                  'SELECT item_uuid, batch_uuid, run_id FROM upload_intents',
                )
                .get())
          r.read<String>('item_uuid'): (
            batch: r.read<String>('batch_uuid'),
            run: r.read<String?>('run_id'),
          ),
      };
    }

    List<String> itemsOf(String? run) => [
      for (final e in where.entries)
        if (e.value.run == run) e.key,
    ];

    /// The server's items: [reasons] per local item (null reason: no hold
    /// reason), and one more `import_failed` item of an unknown parent.
    void serve(
      Map<String, String?> reasons, {
      String? unknownParentIn,
      Map<String, String> errorCodes = const {},
    }) {
      h.api.onListItems = (batch, after) async {
        final items = [
          for (final e in reasons.entries)
            if (where[e.key]!.batch == batch)
              itemJson(
                e.key,
                batchUuid: batch,
                state: 'review_ready',
                reviewVersion: 3,
                holdReason: e.value,
                error: errorCodes[e.key] == null
                    ? null
                    : {'code': errorCodes[e.key]},
              ),
          if (unknownParentIn == batch)
            itemJson(
              'child-of-unknown',
              batchUuid: batch,
              state: 'review_ready',
              reviewVersion: 2,
              holdReason: 'import_failed',
              parentItemUuid: 'unknown-parent',
            ),
        ];
        return UploadItemPage.fromJson({'items': items, 'next_after': null});
      };
    }

    /// The polled summaries say each of [batches] holds a failed import:
    /// Try again (N) reads only such batches.
    Future<void> summarized(Iterable<String> batches) async {
      h.api.onListBatches = (after) async => UploadBatchPage.fromJson({
        'batches': [for (final b in batches) batchJson(b, importFailed: 1)],
        'next_after': null,
      });
      (h.visible as ValueNotifier<bool>).value = true;
      await h.pump();
    }

    test('a batch: one confirmation without edits for each import_failed '
        'item, none for needs_tags or any other, and the number sent is '
        'returned', () async {
      await addTwoMore();
      final run2 = where.values.firstWhere(
        (v) => v.batch != where['u-2']!.batch,
      );
      final inRun2 = itemsOf(run2.run);
      expect(inRun2, hasLength(2));
      serve({inRun2[0]: 'import_failed', inRun2[1]: 'needs_tags'});
      await summarized({run2.batch});
      review.sent.clear();

      final sent = await h.manager.retryFailedImports(batchUuid: run2.batch);
      await h.pump();

      expect(sent.sent, 1);
      expect(review.sent, hasLength(1));
      final (kind, item, body) = review.sent.single;
      expect(kind, ReviewActionKind.commit);
      expect(item, inRun2[0]);
      expect(body['base_review_version'], 3);
      expect(body['edits'], isEmpty);
      expect(body['write_tags'], false);
      expect(body['acknowledged_duplicates'], {
        'library_tracks': <String>[],
        'staged_items': <String>[],
      });
    });

    test('a run: its batches\' import_failed items only, never another '
        'run\'s', () async {
      await addTwoMore();
      final other = where['u-2']!;
      final run2 = where.values.firstWhere((v) => v.batch != other.batch);
      final inRun2 = itemsOf(run2.run);
      serve({
        'u-2': 'import_failed',
        inRun2[0]: 'import_failed',
        inRun2[1]: 'import_failed',
      });
      await summarized({other.batch, run2.batch});
      review.sent.clear();

      final sent = await h.manager.retryFailedImports(runId: run2.run);
      await h.pump();

      expect(sent.sent, 2);
      expect({for (final s in review.sent) s.$2}, inRun2.toSet());
    });

    test('an import_failed item the library change refused is not sent and '
        'not counted; the other failed imports still are', () async {
      await addTwoMore();
      final run2 = where.values.firstWhere(
        (v) => v.batch != where['u-2']!.batch,
      );
      final inRun2 = itemsOf(run2.run);
      expect(inRun2, hasLength(2));
      serve(
        {inRun2[0]: 'import_failed', inRun2[1]: 'import_failed'},
        errorCodes: {inRun2[1]: 'upload_library_changed'},
      );
      await summarized({run2.batch});
      review.sent.clear();

      final sent = await h.manager.retryFailedImports(batchUuid: run2.batch);
      await h.pump();

      expect(sent.sent, 1);
      expect(review.sent.map((s) => s.$2), [inRun2[0]]);
    });

    test('an import_failed item with saved edits here is not sent and is '
        'counted as kept; one whose draft holds no edit is sent', () async {
      await addTwoMore();
      final run2 = where.values.firstWhere(
        (v) => v.batch != where['u-2']!.batch,
      );
      final inRun2 = itemsOf(run2.run);
      expect(inRun2, hasLength(2));
      serve({inRun2[0]: 'import_failed', inRun2[1]: 'import_failed'});
      final edited = encodeDraft(const MetadataEdit.empty().set('artist', 'X'));
      await h.store.update(h.token, [inRun2[0]], draftJson: Value(edited));
      await h.store.update(h.token, [
        inRun2[1],
      ], draftJson: Value(encodeDraft(const MetadataEdit.empty())));
      await summarized({run2.batch});
      review.sent.clear();

      final r = await h.manager.retryFailedImports(batchUuid: run2.batch);
      await h.pump();

      expect(r.sent, 1);
      expect(r.kept, 1);
      expect(review.sent.single.$2, inRun2[1]);
      final first = await h.store.find(h.token, inRun2[0]);
      expect(first!.draftJson, edited);
      expect(first.lastState, 'review_ready');
    });

    test('an import_failed item with saved edits whose intent here is still '
        'at the receipt\'s state is kept, not sent', () async {
      await addTwoMore();
      final run2 = where.values.firstWhere(
        (v) => v.batch != where['u-2']!.batch,
      );
      final inRun2 = itemsOf(run2.run);
      serve({inRun2[0]: 'import_failed'});
      final edited = encodeDraft(const MetadataEdit.empty().set('artist', 'X'));
      await h.store.update(h.token, [inRun2[0]], draftJson: Value(edited));
      await summarized({run2.batch});
      // Confirm was tapped: the intent is at the receipt's state until the
      // batch's items are listed again.
      await h.store.update(h.token, [
        inRun2[0],
      ], lastState: const Value('committing'));
      expect((await h.store.find(h.token, inRun2[0]))!.lastState, 'committing');
      review.sent.clear();

      final r = await h.manager.retryFailedImports(batchUuid: run2.batch);
      await h.pump();

      expect(r.kept, 1);
      expect(r.sent, 0);
      expect(review.sent, isEmpty);
    });

    test('an item with no hold reason is not sent', () async {
      await addTwoMore();
      serve({'u-2': null});
      await summarized({where['u-2']!.batch});
      review.sent.clear();

      expect(
        (await h.manager.retryFailedImports(
          batchUuid: where['u-2']!.batch,
        )).sent,
        0,
      );
      await h.pump();
      expect(review.sent, isEmpty);
    });

    test(
      'an import_failed item of another device is adopted and sent',
      () async {
        await addTwoMore();
        final batch = where['u-2']!.batch;
        h.api.onListItems = (b, after) async => UploadItemPage.fromJson({
          'items': [
            itemJson(
              'other-1',
              batchUuid: batch,
              state: 'review_ready',
              reviewVersion: 4,
              holdReason: 'import_failed',
            ),
          ],
          'next_after': null,
        });
        await summarized({batch});
        h.api.onGetItem = (item) async => UploadItem.fromJson(
          itemJson(
            item,
            batchUuid: batch,
            state: 'review_ready',
            reviewVersion: 4,
            holdReason: 'import_failed',
          ),
        );
        review.sent.clear();

        final sent = await h.manager.retryFailedImports(batchUuid: batch);
        await h.pump();

        expect(sent.sent, 1);
        expect([for (final s in review.sent) s.$2], ['other-1']);
        expect(review.sent.single.$3['base_review_version'], 4);
      },
    );

    test('an item whose parent this device does not hold is skipped and '
        'not counted; the others are still sent', () async {
      await addTwoMore();
      final batch = where['u-2']!.batch;
      serve({'u-2': 'import_failed'}, unknownParentIn: batch);
      await summarized({batch});
      final defaultGet = h.api.onGetItem;
      h.api.onGetItem = (item) async => item == 'child-of-unknown'
          ? UploadItem.fromJson(
              itemJson(
                item,
                batchUuid: batch,
                state: 'review_ready',
                reviewVersion: 2,
                holdReason: 'import_failed',
                parentItemUuid: 'unknown-parent',
              ),
            )
          : defaultGet(item);
      review.sent.clear();

      final sent = await h.manager.retryFailedImports(batchUuid: batch);
      await h.pump();

      expect(sent.sent, 1);
      expect([for (final s in review.sent) s.$2], ['u-2']);
    });

    test('a page that cannot be read ends the call and reaches the '
        'caller', () async {
      await addTwoMore();
      await summarized({where['u-2']!.batch});
      h.api.onListItems = (batch, after) async =>
          throw NetworkException('lost', attemptsMade: 1);
      await expectLater(
        h.manager.retryFailedImports(batchUuid: where['u-2']!.batch),
        throwsA(isA<NetworkException>()),
      );
    });

    test('exactly one of the run and the batch is given', () async {
      await expectLater(
        h.manager.retryFailedImports(),
        throwsA(isA<AssertionError>()),
      );
      await expectLater(
        h.manager.retryFailedImports(runId: 'r', batchUuid: 'b'),
        throwsA(isA<AssertionError>()),
      );
    });
  });
}
