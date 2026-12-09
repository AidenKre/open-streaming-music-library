// Retrying a failed item (`POST …/retry {expected_review_version}`): a
// retryable `failed` item goes back to `validating`, or to `allocated` when the
// server no longer has its source, with `review_version + 1`; anything else
// answers 409 `upload_item_not_retryable`; a stale version 409
// `upload_review_version_conflict`. The manager reads the item's current
// version first (the status is authoritative), sends the retry once, and stores
// the answer. Back to `allocated` means the bytes go again: a fresh transfer id
// and a pass. A stale retry never revives an item the server ended. Another
// server's answer leaves the row exactly as it was.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_run_store.dart' show UploadRun;
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  late UploadHarness h;
  late ValueNotifier<bool> visible;

  setUp(() async {
    visible = ValueNotifier(false);
    h = await UploadHarness.create(visible: visible);
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'failed', batchUuid: 'u-1');
    await h.pump();
    await h.store.update(h.token, [
      'u-2',
    ], lastErrorCode: const Value('probe_timeout'));
  });
  tearDown(() => h.dispose());

  void serverItem(String state, {int version = 3, String? code}) {
    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: state,
        reviewVersion: version,
        error: code == null ? null : {'code': code, 'retryable': true},
      ),
    );
  }

  Future<Map<String, Object?>> row() async =>
      (await h.db
              .customSelect(
                "SELECT last_state, last_error_code, transfer_operation_uuid "
                "FROM upload_intents WHERE item_uuid = 'u-2'",
              )
              .getSingle())
          .data;

  List<String> retries() => [
    for (final c in h.api.calls)
      if (c.startsWith('retry')) c,
  ];

  test('a retryable failure is retried at the current version and the item '
      'goes back to checking', () async {
    serverItem('failed', version: 3, code: 'probe_timeout');
    int? sentVersion;
    h.api.onRetry = (item, version) async {
      sentVersion = version;
      return UploadItem.fromJson(
        itemJson(
          item,
          batchUuid: 'u-1',
          state: 'validating',
          reviewVersion: version + 1,
        ),
      );
    };

    final outcome = await h.manager.retry('u-2');
    await h.pump();

    expect(outcome, RetryOutcome.accepted);
    expect(sentVersion, 3);
    expect(retries(), hasLength(1));
    final r = await row();
    expect(r['last_state'], 'validating');
    expect(r['last_error_code'], isNull);
  });

  test('a retry the server answers with allocated sends the file again under '
      'a fresh transfer id', () async {
    serverItem('failed', code: 'upload_source_missing');
    final before = (await row())['transfer_operation_uuid'];
    final putsBefore = h.api.openPuts.length;
    h.api.onRetry = (item, version) async {
      // From now on the server's status says the item waits for its bytes.
      serverItem('allocated', version: version + 1);
      return UploadItem.fromJson(
        itemJson(
          item,
          batchUuid: 'u-1',
          state: 'allocated',
          reviewVersion: version + 1,
        ),
      );
    };

    await h.manager.retry('u-2');
    await h.pump();

    final r = await row();
    expect(r['transfer_operation_uuid'], isNotNull);
    expect(r['transfer_operation_uuid'], isNot(before));
    expect(h.api.openPuts.length, putsBefore + 1);
  });

  test('a lost answer, then a second tap: the 409 path finds the item '
      'allocated and stores it under a fresh transfer id, and the row reads '
      'Queued, never Checking', () async {
    serverItem('failed', code: 'upload_source_missing');
    final before = (await row())['transfer_operation_uuid'];
    final putsBefore = h.api.openPuts.length;
    h.api.onRetry = (item, version) async {
      // The server moved the item to allocated, but the answer was lost.
      serverItem('allocated', version: version + 1);
      throw NetworkException('lost', attemptsMade: 1);
    };
    await expectLater(h.manager.retry('u-2'), throwsA(isA<NetworkException>()));
    expect((await row())['last_state'], 'failed');

    h.api.onRetry = (_, _) async =>
        throw apiError(409, 'upload_item_not_retryable', retryable: false);
    final outcome = await h.manager.retry('u-2');
    await h.pump();

    expect(outcome, RetryOutcome.notRetryable);
    final r = await row();
    // The pass the retry asked for already started the send.
    expect(r['last_state'], 'transferring');
    expect(r['transfer_operation_uuid'], isNotNull);
    expect(r['transfer_operation_uuid'], isNot(before));
    expect(
      h.api.openPuts.length,
      putsBefore + 1,
      reason: 'the file goes out again',
    );
    final shown = overviewOfIntents(
      intents: await h.store.forBinding(h.token),
      progress: const {},
      availability: UploadsAvailability.available,
    ).rows.single;
    expect(shown.statusText, isNot('Checking'));
  });

  test(
    'a Cancel tapped while Retry is in flight leaves the row cancelling',
    () async {
      serverItem('failed', code: 'probe_timeout');
      h.api.onRetry = (item, version) async {
        await h.store.update(h.token, [
          'u-2',
        ], lastState: const Value('cancelling'));
        return UploadItem.fromJson(
          itemJson(
            item,
            batchUuid: 'u-1',
            state: 'validating',
            reviewVersion: version + 1,
          ),
        );
      };

      final outcome = await h.manager.retry('u-2');
      await h.pump();

      expect(outcome, RetryOutcome.accepted);
      expect((await row())['last_state'], 'cancelling');
      expect((await row())['last_error_code'], 'probe_timeout');
    },
  );

  test('a retry answered allocated while the row is no longer failed writes '
      'nothing, and the file is not sent', () async {
    serverItem('failed', code: 'upload_source_missing');
    final putsBefore = h.api.openPuts.length;
    h.api.onRetry = (item, version) async {
      await h.store.update(h.token, [
        'u-2',
      ], lastState: const Value('cancelling'));
      return UploadItem.fromJson(
        itemJson(
          item,
          batchUuid: 'u-1',
          state: 'allocated',
          reviewVersion: version + 1,
        ),
      );
    };
    final before = (await row())['transfer_operation_uuid'];

    final outcome = await h.manager.retry('u-2');
    await h.pump();

    expect(outcome, RetryOutcome.accepted);
    final r = await row();
    // The pass the retry asks for sends the cancel the user tapped.
    expect(r['last_state'], anyOf('cancelling', 'cancelled'));
    expect(r['transfer_operation_uuid'], before);
    expect(h.api.openPuts.length, putsBefore);
  });

  Future<UploadRun> theRun() async => (await h.runs.forBinding(h.token)).single;

  test(
    'a retry the server answers with checking reopens the finished upload',
    () async {
      expect((await theRun()).state, UploadRunState.done);
      serverItem('failed', code: 'probe_timeout');
      h.api.onRetry = (item, version) async => UploadItem.fromJson(
        itemJson(
          item,
          batchUuid: 'u-1',
          state: 'validating',
          reviewVersion: version + 1,
        ),
      );

      await h.manager.retry('u-2');

      expect((await theRun()).state, UploadRunState.sending);
    },
  );

  test('a retry in a cancelled upload leaves it cancelled', () async {
    final run = await theRun();
    expect(run.state, UploadRunState.done);
    await h.runs.update(h.token, run.runId, state: UploadRunState.cancelled);
    serverItem('failed', code: 'probe_timeout');
    h.api.onRetry = (item, version) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: 'validating',
        reviewVersion: version + 1,
      ),
    );

    await h.manager.retry('u-2');

    expect((await theRun()).state, UploadRunState.cancelled);
  });

  test(
    'a retry whose answer leaves the file failed keeps the upload done',
    () async {
      expect((await theRun()).state, UploadRunState.done);
      h.api.onGetItem = (item) async => UploadItem.fromJson(
        itemJson(
          item,
          batchUuid: 'u-1',
          state: 'failed',
          reviewVersion: 3,
          error: {'code': 'upload_archive_corrupt', 'retryable': false},
        ),
      );
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_archive_children_held', retryable: false);

      expect(await h.manager.retry('u-2'), RetryOutcome.archiveChildrenHeld);

      expect((await theRun()).state, UploadRunState.done);
    },
  );

  test('a stale retry never revives an item the server ended: the row '
      'mirrors the server and nothing else is sent', () async {
    serverItem('expired', version: 3);
    h.api.onRetry = (_, _) async =>
        throw apiError(409, 'upload_item_not_retryable', retryable: false);

    final outcome = await h.manager.retry('u-2');
    await h.pump();

    expect(outcome, RetryOutcome.notRetryable);
    expect(retries(), hasLength(1));
    expect((await row())['last_state'], 'expired');
  });

  test('a second tap after a lost answer: the 409 finds the item validating '
      'one version higher, which is this retry having happened, not a '
      'change', () async {
    var gets = 0;
    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: gets++ == 0 ? 'failed' : 'validating',
        reviewVersion: gets == 1 ? 3 : 4,
      ),
    );
    h.api.onRetry = (_, _) async =>
        throw apiError(409, 'upload_review_version_conflict', retryable: false);

    final outcome = await h.manager.retry('u-2');
    await h.pump();

    expect(outcome, RetryOutcome.accepted);
    expect((await row())['last_state'], 'validating');
  });

  test('a version that moved meanwhile: the row takes the server state and '
      'the user is told it changed', () async {
    var gets = 0;
    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: gets++ == 0 ? 'failed' : 'validating',
        reviewVersion: gets == 1 ? 3 : 5,
      ),
    );
    h.api.onRetry = (_, _) async =>
        throw apiError(409, 'upload_review_version_conflict', retryable: false);

    final outcome = await h.manager.retry('u-2');
    await h.pump();

    expect(outcome, RetryOutcome.changed);
    expect(retries(), hasLength(1));
    expect((await row())['last_state'], 'validating');
  });

  test('a truly review_ready row stays review_ready when the 409 reread says '
      'duplicate_conflict', () async {
    await h.store.update(h.token, [
      'u-2',
    ], lastState: const Value('review_ready'));
    var gets = 0;
    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: gets++ == 0 ? 'review_ready' : 'duplicate_conflict',
        reviewVersion: 3,
      ),
    );
    h.api.onRetry = (_, _) async =>
        throw apiError(409, 'upload_item_not_retryable', retryable: false);

    final outcome = await h.manager.retry('u-2');
    await h.pump();

    expect(outcome, RetryOutcome.notRetryable);
    expect(gets, 2);
    expect((await row())['last_state'], 'review_ready');
  });

  test("another server's answer leaves the row exactly as it was", () async {
    serverItem('failed', code: 'probe_timeout');
    h.api.onRetry = (_, _) async {
      // As the real UploadsApi does: report to the gate, then rethrow.
      final e = ServerInstanceChangedException(
        boundInstanceId: 'inst-1',
        servedBy: 'inst-2',
      );
      h.gate.gate.reportDifferentInstance(h.gate.gate.verifiedConnection!, e);
      throw e;
    };
    final before = await row();

    await expectLater(
      h.manager.retry('u-2'),
      throwsA(isA<ServerInstanceChangedException>()),
    );
    await h.pump();

    expect(await row(), before);
  });

  test(
    'a lost answer is an error for the user; the row is unchanged',
    () async {
      serverItem('failed', code: 'probe_timeout');
      h.api.onRetry = (_, _) async =>
          throw NetworkException('lost', attemptsMade: 1);
      final before = await row();

      await expectLater(
        h.manager.retry('u-2'),
        throwsA(isA<NetworkException>()),
      );
      expect(await row(), before);
    },
  );

  test('an item this device has no record of is refused to the caller: '
      'nothing is sent', () async {
    final callsBefore = h.api.calls.length;
    await expectLater(
      h.manager.retry('no-such-item'),
      throwsA(isA<UploadIntentMissing>()),
    );
    expect(h.api.calls.length, callsBefore);
  });

  test('offline, nothing is sent', () async {
    final callsBefore = h.api.calls.length;
    h.offline = true;
    await expectLater(
      h.manager.retry('u-2'),
      throwsA(isA<UploadsUnavailable>()),
    );
    expect(retries(), isEmpty);
    expect(h.api.calls.length, callsBefore);
  });

  group('the server\'s retryable flag of a failed item is stored', () {
    void listed(
      String state, {
      Object? flag,
      String code = 'a_code_this_app_does_not_know',
    }) {
      h.api.onListBatches = (after) async => UploadBatchPage.fromJson({
        'batches': [batchJson('u-1')],
        'next_after': null,
      });
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': [
          itemJson(
            'u-2',
            batchUuid: 'u-1',
            state: state,
            error: {'code': code, 'retryable': ?flag},
          ),
        ],
        'next_after': null,
      });
    }

    Future<Object?> stored() async =>
        (await h.db
                .customSelect(
                  "SELECT last_error_retryable AS f "
                  "FROM upload_intents WHERE item_uuid = 'u-2'",
                )
                .getSingle())
            .data['f'];

    test('a failed item the listing calls retryable still offers Retry after '
        'a restart', () async {
      expect(
        (await h.overviewRow()).offersRetry,
        isTrue,
        reason: 'the code list alone offers it here',
      );
      listed('failed', flag: false);
      visible.value = true;
      await h.pump();
      expect(await stored(), 0);
      expect((await h.overviewRow()).offersRetry, isFalse);

      listed('failed', flag: true);
      visible.value = false;
      await h.pump();
      visible.value = true;
      await h.pump();
      expect(await stored(), 1);

      h.manager = h.build();
      h.manager.start();
      await h.pump();
      expect((await h.overviewRow()).offersRetry, isTrue);
    });

    test(
      'a failed item the listing calls not retryable is still not offered '
      'Retry after a restart, though its error code alone would offer it',
      () async {
        expect(
          (await h.overviewRow()).offersRetry,
          isTrue,
          reason: 'with no stored flag the code probe_timeout offers Retry',
        );
        listed('failed', flag: false, code: 'probe_timeout');
        visible.value = true;
        await h.pump();
        expect(await stored(), 0);
        expect((await h.overviewRow()).offersRetry, isFalse);

        visible.value = false;
        await h.pump();
        h.manager = h.build();
        h.manager.start();
        await h.pump();
        expect(await stored(), 0);
        expect(
          (await h.overviewRow()).offersRetry,
          isFalse,
          reason: 'the stored flag outlives the manager that wrote it',
        );
      },
    );

    test('an item that is not failed on the server stores null', () async {
      listed('failed', flag: true);
      visible.value = true;
      await h.pump();
      expect(await stored(), 1);

      listed('validating', flag: true);
      visible.value = false;
      await h.pump();
      visible.value = true;
      await h.pump();
      expect(await stored(), isNull);
    });
  });
}
