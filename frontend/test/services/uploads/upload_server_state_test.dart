// What the server says about a file is written to its row in one way: state,
// error code and Retry flag together.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';

/// What a row holds of the server's answer: state, error code, Retry flag.
typedef _Said = (String, String?, bool?);

UploadItem _item(
  String uuid,
  String state, {
  String? code,
  bool? retryable,
  String? parent,
}) => UploadItem.fromJson(
  itemJson(
    uuid,
    state: state,
    parentItemUuid: parent,
    error: code == null ? null : {'code': code, 'retryable': retryable},
  ),
);

class _Rows {
  _Rows(this.db, this.store, this.token, this.clock);
  final AppDatabase db;
  final UploadIntentStore store;
  final String token;
  final FakeClock clock;

  static Future<_Rows> create() async {
    final db = testDatabase();
    final token = await seedTestBinding(db, reconciled: true);
    final clock = FakeClock(startUtcMs: 5000);
    final store = UploadIntentStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: clock,
    );
    return _Rows(db, store, token, clock);
  }

  Future<void> put(
    String uuid,
    String state, {
    String? code,
    bool? retryable,
  }) async {
    await store.insertAll(token, [newIntent(uuid)], state: .of(state));
    await store.update(
      token,
      [uuid],
      lastErrorCode: Value(code),
      lastErrorRetryable: Value(retryable),
    );
  }

  Future<_Said> of(String uuid) async {
    final row = (await store.find(token, uuid))!;
    return (row.lastState, row.lastErrorCode, row.lastErrorRetryable);
  }
}

void _failedAgain() {
  group('a failed row that a read reports failed again', () {
    test('takes each newer reason and flag', () async {
      final rows = await _Rows.create();
      await rows.put('i-1', 'failed', code: 'probe_timeout', retryable: true);
      const reads = <(String?, bool?)>[
        ('upload_invalid_audio', false),
        ('upload_invalid_audio', true),
        ('probe_unavailable', null),
        ('probe_unavailable', false),
        (null, null),
        ('probe_timeout', true),
      ];
      for (final (code, retryable) in reads) {
        await rows.store.mirrorServerStates(rows.token, [
          _item('i-1', 'failed', code: code, retryable: retryable),
        ]);
        expect(await rows.of('i-1'), ('failed', code, retryable));
      }
    });

    test('is not written when the read agrees with it', () async {
      final rows = await _Rows.create();
      await rows.put('i-1', 'failed', code: 'probe_timeout', retryable: true);
      await rows.put('i-2', 'failed');
      rows.clock.advance(const Duration(seconds: 3));

      await rows.store.mirrorServerStates(rows.token, [
        _item('i-1', 'failed', code: 'probe_timeout', retryable: true),
        _item('i-2', 'failed'),
      ]);

      for (final uuid in ['i-1', 'i-2']) {
        final row = await rows.store.find(rows.token, uuid);
        expect(row?.updatedAtMs, 5000, reason: uuid);
      }
    });

    test('keeps the reason this device or a refused Retry gave it', () async {
      final rows = await _Rows.create();
      const kept = [
        'storage_limit_exceeded',
        'upload_too_large',
        'permission_refused',
        'upload_archive_children_held',
      ];
      for (final code in kept) {
        await rows.put(code, 'failed', code: code, retryable: false);
      }

      await rows.store.mirrorServerStates(rows.token, [
        for (final code in kept)
          _item(
            code,
            'failed',
            code: 'upload_archive_corrupt',
            retryable: true,
          ),
      ]);

      for (final code in kept) {
        expect(await rows.of(code), ('failed', code, false), reason: code);
      }
    });
  });
}

void _cancelledThere() {
  group('a failed row that a read reports cancelled', () {
    test('keeps a refusal of this device, and nothing else', () async {
      final rows = await _Rows.create();
      const refusals = [
        'storage_limit_exceeded',
        'upload_too_large',
        'permission_refused',
      ];
      const others = ['upload_archive_children_held', 'probe_timeout'];
      for (final code in [...refusals, ...others]) {
        await rows.put(code, 'failed', code: code);
      }
      await rows.put('none', 'failed');

      await rows.store.mirrorServerStates(rows.token, [
        for (final uuid in [...refusals, ...others, 'none'])
          _item(uuid, 'cancelled'),
      ]);

      for (final code in refusals) {
        expect(await rows.of(code), ('failed', code, null), reason: code);
      }
      for (final uuid in [...others, 'none']) {
        expect(await rows.of(uuid), ('cancelled', null, null), reason: uuid);
      }
    });
  });
}

void _oneWrite() {
  group('a server state taken over', () {
    test('has the flag only of a failed item, and clears an old one', () async {
      final rows = await _Rows.create();
      await rows.put('f', 'validating');
      await rows.put('a', 'failed', code: 'probe_timeout', retryable: true);

      await rows.store.takeServerState(
        rows.token,
        _item('f', 'failed', code: 'probe_timeout', retryable: true),
      );
      // The server flags a dead transfer too; only a failed file has Retry.
      await rows.store.takeServerState(
        rows.token,
        _item('a', 'allocated', code: 'upload_interrupted', retryable: true),
      );

      expect(await rows.of('f'), ('failed', 'probe_timeout', true));
      expect(await rows.of('a'), ('allocated', 'upload_interrupted', null));
    });

    test(
      'writes only a row in the given states, with the given code',
      () async {
        final rows = await _Rows.create();
        await rows.put('in', 'validating');
        await rows.put('out', 'cancelling');

        for (final uuid in ['in', 'out']) {
          await rows.store.takeServerState(
            rows.token,
            _item(uuid, 'failed', code: 'probe_timeout', retryable: false),
            code: 'review_stale',
            onlyIfStateIn: const {.validating},
          );
        }

        expect(await rows.of('in'), ('failed', 'review_stale', false));
        expect(await rows.of('out'), ('cancelling', null, null));
      },
    );

    test('is stored with the flag when a listed song is adopted', () async {
      final rows = await _Rows.create();
      await rows.put('zip', 'expanded');

      await rows.store.adoptListedItems(rows.token, [
        _item(
          's-1',
          'failed',
          code: 'probe_timeout',
          retryable: true,
          parent: 'zip',
        ),
        _item(
          's-2',
          'allocated',
          code: 'upload_interrupted',
          retryable: true,
          parent: 'zip',
        ),
      ]);

      expect(await rows.of('s-1'), ('failed', 'probe_timeout', true));
      expect(await rows.of('s-2'), ('allocated', 'upload_interrupted', null));
    });
  });
}

/// A review transport whose send the server refuses.
class _RefusedReview implements UploadReviewTransport {
  @override
  Future<Map<String, dynamic>> send(
    ReviewActionKind kind,
    String itemUuid,
    String frozenBodyJson, {
    Future<void>? abortTrigger,
  }) async => throw apiError(409, 'upload_item_not_committable');
}

/// One picked file `u-2`, its PUT open.
Future<UploadHarness> _sending() async {
  final h = await UploadHarness.create(review: _RefusedReview());
  addTearDown(h.dispose);
  h.feature = const AdvertisedFeature(
    UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
    fromCache: false,
  );
  await h.verify();
  await h.manager.addFiles([await h.file('a.flac', 'abc')]);
  await h.pump();
  return h;
}

/// The server holds `u-2` as failed and would retry it.
void _serverFailed(UploadHarness h) =>
    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: 'failed',
        reviewVersion: 1,
        error: {'code': 'probe_timeout', 'retryable': true},
      ),
    );

Future<_Said> _stored(UploadHarness h) async {
  final row = (await h.store.find(h.token, 'u-2'))!;
  return (row.lastState, row.lastErrorCode, row.lastErrorRetryable);
}

void _answersThatEndAFile() {
  group('an answer that ends a file as failed stores its Retry flag', () {
    test('a refused upload of the bytes', () async {
      final h = await _sending();
      _serverFailed(h);
      h.api.openPuts.single.fail(
        apiError(400, 'upload_digest_mismatch', retryable: false),
      );
      await h.pump();

      // The file's own reason, not the refusal of the send.
      expect(await _stored(h), ('failed', 'probe_timeout', true));
    });

    test('an accepted upload of the bytes', () async {
      final h = await _sending();
      h.api.openPuts.single.complete(
        state: 'failed',
        batchUuid: 'u-1',
        error: {'code': 'probe_timeout', 'retryable': true},
      );
      await h.pump();

      expect(await _stored(h), ('failed', 'probe_timeout', true));
    });

    test('a refused Cancel', () async {
      final h = await _sending();
      h.api.openPuts.single.complete(batchUuid: 'u-1');
      await h.pump();
      _serverFailed(h);
      h.api.onCancel = (_) async =>
          throw apiError(409, 'upload_item_not_cancellable');

      await h.manager.cancel('u-2');
      await h.pump();

      expect(await _stored(h), ('failed', 'probe_timeout', true));
    });

    test('a refused review answer', () async {
      final h = await _sending();
      h.api.openPuts.single.complete(state: 'review_ready', batchUuid: 'u-1');
      await h.pump();
      _serverFailed(h);

      await h.manager.submitReviewAction(
        'u-2',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: {'base_review_version': 1, 'write_tags': false},
      );
      await h.pump();

      expect(await _stored(h), ('failed', 'upload_item_not_committable', true));
    });

    test('a refused Retry', () async {
      final h = await _sending();
      h.api.openPuts.single.complete(state: 'failed', batchUuid: 'u-1');
      await h.pump();
      _serverFailed(h);
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_review_version_conflict');

      expect(await h.manager.retry('u-2'), RetryOutcome.changed);

      expect(await _stored(h), ('failed', 'probe_timeout', true));
    });
  });
}

/// A shown page whose batch `b-1` counts the same here and on the server, so
/// only the status poll reads its files.
Future<void> _pollReads(
  List<Map<String, dynamic>> items,
  Future<void> Function(UploadHarness h) check,
) async {
  final visible = ValueNotifier(false);
  final h = await UploadHarness.create(visible: visible);
  addTearDown(() async {
    await h.dispose();
    visible.dispose();
  });
  await h.verify();
  await h.store.adoptListedItems(h.token, [
    _item('checking', 'validating'),
    _item('f', 'failed', code: 'probe_timeout', retryable: true),
  ]);
  h.api.onListBatches = (_) async => UploadBatchPage.fromJson({
    'batches': [
      {
        ...batchJson('b-1'),
        'state_counts': {'validating': 1, 'failed': 1},
      },
    ],
    'next_after': null,
  });
  h.api.onListItems = (_, _) async =>
      UploadItemPage.fromJson({'items': items, 'next_after': null});
  visible.value = true;
  await h.pump();
  await check(h);
}

void _statusPoll() {
  group('the status poll', () {
    test(
      'gives a failed row of a batch it reads the newer reason and flag',
      () {
        return _pollReads(
          [
            itemJson('checking', state: 'validating'),
            itemJson(
              'f',
              state: 'failed',
              error: {'code': 'upload_invalid_audio', 'retryable': false},
            ),
          ],
          (h) async {
            final row = (await h.store.find(h.token, 'f'))!;
            expect(
              (row.lastState, row.lastErrorCode, row.lastErrorRetryable),
              ('failed', 'upload_invalid_audio', false),
            );
          },
        );
      },
    );
  });
}

void main() {
  _failedAgain();
  _cancelledThere();
  _oneWrite();
  _answersThatEndAFile();
  _statusPoll();
}
