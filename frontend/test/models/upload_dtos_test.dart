// Upload API DTOs mirror the server (backend/app/models/uploads.py:
// snake_case, unix-second times). Parsing tolerates unknown fields; a
// required field missing or of the wrong type is a FormatException; a
// nullable field keeps null as unknown, never 0.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';

import '../helpers/answer_keys.dart';
import '../helpers/fake_uploads_api.dart' show batchJson;

const _sha = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

/// An item exactly as the server's `UploadItemOut` serializes it.
Map<String, dynamic> _itemJson() => {
  'item_uuid': '11111111-1111-4111-8111-111111111111',
  'batch_uuid': '22222222-2222-4222-8222-222222222222',
  'parent_item_uuid': null,
  'filename': 'Song.flac',
  'selection_index': 0,
  'member_order_key': '',
  'state': 'allocated',
  'expected_bytes': 3,
  'expected_sha256': _sha,
  'received_bytes': 0,
  'review_version': 0,
  'error': null,
  'created_at': 1762800000,
  'updated_at': 1762800001,
};

Map<String, dynamic> _batchJson() => {
  'batch_uuid': '22222222-2222-4222-8222-222222222222',
  'label': null,
  'created_at': 1762800000,
  'updated_at': 1762800001,
  'item_count': 2,
  'state_counts': {'allocated': 1, 'receiving': 1},
  'items_path': '/tracks/uploads/22222222-2222-4222-8222-222222222222/items',
};

/// The counts of [t], in the order the server lists its groups.
List<int> _countsOf(UploadTally t) => [
  t.imported,
  t.skipped,
  t.needReview,
  t.failed,
  t.waitingToCheck,
  t.queued,
  t.uploading,
  t.importing,
  t.cancelled,
  t.expired,
];

void _unreadFieldTests() {
  group('fields of the server that the app does not read', () {
    test('an imported item is read without them, and with them', () {
      final read = {
        'item_uuid': 'i-1',
        'batch_uuid': 'b-1',
        'filename': 'Song.flac',
        'selection_index': 4,
        'state': 'imported',
        'expected_bytes': 3,
        'review_version': 2,
        'result_track_uuid': 't-1',
      };
      const unread = {
        'member_order_key': 'd/01.flac',
        'received_bytes': 3,
        'expected_sha256': _sha,
        'created_at': 1762800000,
        'updated_at': 1762800001,
        'kind': 'audio',
        'result_revision': 7,
        'duplicate_kind': null,
      };
      for (final json in [
        read,
        {...read, ...unread},
      ]) {
        final item = UploadItem.fromJson(json);
        expect(item.itemUuid, 'i-1');
        expect(item.batchUuid, 'b-1');
        expect(item.selectionIndex, 4);
        expect(item.expectedBytes, 3);
        expect(item.resultTrackUuid, 't-1');
        expect(item.toReceipt(), {
          'item_uuid': 'i-1',
          'state': 'imported',
          'review_version': 2,
        });
      }
    });

    test('an archive is read without them; 0 skipped files stay 0', () {
      final archive = UploadItem.fromJson({
        'item_uuid': 'zip-1',
        'batch_uuid': 'b-1',
        'filename': 'Album.zip',
        'selection_index': 0,
        'state': 'expanded',
        'review_version': 0,
        'skipped_members': 0,
      });
      expect(archive.skippedMembers, 0);
    });

    test('a batch is read without them, and with them', () {
      final read = {
        'batch_uuid': 'b-1',
        'label': 'Friday',
        'created_at': 1762800000,
        'updated_at': 1762800001,
        'item_count': 2,
        'state_counts': {'receiving': 2},
        'failed_imports': 1,
      };
      const unread = {
        'items_path': '/tracks/uploads/b-1/items',
        'auto_import': true,
      };
      for (final json in [
        read,
        {...read, ...unread},
      ]) {
        final batch = UploadBatch.fromJson(json);
        expect(batch.batchUuid, 'b-1');
        expect(batch.label, 'Friday');
        expect(batch.createdAt, 1762800000);
        expect(batch.updatedAt, 1762800001);
        expect(batch.itemCount, 2);
        expect(batch.stateCounts, {'receiving': 2});
        expect(batch.importFailed, 1);
      }
    });
  });
}

void _tallySumTests() {
  test('the total is the sum of ten different counts, also added to none', () {
    // Powers of two: no wrong choice of counts adds up to the same total.
    const tally = UploadTally(
      imported: 1,
      skipped: 2,
      needReview: 4,
      failed: 8,
      waitingToCheck: 16,
      queued: 32,
      uploading: 64,
      importing: 128,
      cancelled: 256,
      expired: 512,
    );
    expect(tally.total, 1023);
    expect(_countsOf(UploadTally.none + tally), _countsOf(tally));
    expect(UploadTally.none.total, 0);
  });
}

void main() {
  _unreadFieldTests();
  _tallySumTests();

  group('UploadItem', () {
    test('parses the fields of the server item', () {
      final item = UploadItem.fromJson(_itemJson());

      expect(item.itemUuid, '11111111-1111-4111-8111-111111111111');
      expect(item.batchUuid, '22222222-2222-4222-8222-222222222222');
      expect(item.parentItemUuid, isNull);
      expect(item.filename, 'Song.flac');
      expect(item.selectionIndex, 0);
      expect(item.rawState, 'allocated');
      expect(item.expectedBytes, 3);
      expect(item.reviewVersion, 0);
      expect(item.error, isNull);
      expect(item.duplicateCheck, isNull);
    });

    test('a parent and an error are read', () {
      final item = UploadItem.fromJson({
        ..._itemJson(),
        'state': 'failed',
        'parent_item_uuid': '33333333-3333-4333-8333-333333333333',
        'error': {
          'code': 'upload_digest_mismatch',
          'message': 'bytes differ',
          'retryable': false,
        },
      });

      expect(item.parentItemUuid, '33333333-3333-4333-8333-333333333333');
      expect(item.error!.code, 'upload_digest_mismatch');
      expect(item.error!.retryable, isFalse);
    });

    test('unknown fields are ignored', () {
      final item = UploadItem.fromJson({
        ..._itemJson(),
        'detected_metadata': {'title': 'x'},
        'tag_write_supported': true,
        'something_new': [1, 2],
      });

      expect(item.filename, 'Song.flac');
    });

    test('every state parses; an unknown one is kept raw', () {
      const states = [
        'allocated',
        'receiving',
        'validating',
        'review_ready',
        'committing',
        'imported',
        'duplicate',
        'expanded',
        'failed',
        'duplicate_conflict',
        'expired',
        'cancelled',
      ];
      for (final state in states) {
        expect(
          UploadItem.fromJson({..._itemJson(), 'state': state}).rawState,
          state,
          reason: state,
        );
      }

      final future = UploadItem.fromJson({..._itemJson(), 'state': 'paused'});
      expect(future.rawState, 'paused');
    });

    test('null expected bytes stay null (unknown, never 0)', () {
      final item = UploadItem.fromJson({
        ..._itemJson(),
        'expected_bytes': null,
      });

      expect(item.expectedBytes, isNull);
    });

    test('an error with a null retryable keeps it null', () {
      final item = UploadItem.fromJson({
        ..._itemJson(),
        'error': {
          'code': 'upload_interrupted',
          'message': null,
          'retryable': null,
        },
      });

      expect(item.error!.code, 'upload_interrupted');
      expect(item.error!.retryable, isNull);
    });

    test('a required field missing is a FormatException', () {
      for (final key in [
        'item_uuid',
        'batch_uuid',
        'filename',
        'selection_index',
        'state',
        'review_version',
      ]) {
        final json = _itemJson()..remove(key);
        expect(
          () => UploadItem.fromJson(json),
          throwsFormatException,
          reason: key,
        );
      }
    });

    test('a required field null is a FormatException', () {
      for (final key in ['item_uuid', 'state', 'review_version']) {
        final json = {..._itemJson(), key: null};
        expect(
          () => UploadItem.fromJson(json),
          throwsFormatException,
          reason: key,
        );
      }
    });

    test('a field of the wrong type is a FormatException', () {
      final cases = <String, Object?>{
        'item_uuid': 7,
        'filename': ['x'],
        'selection_index': '0',
        'review_version': true,
        'expected_bytes': '3',
        'parent_item_uuid': 5,
        'error': 'boom',
      };
      for (final MapEntry(:key, :value) in cases.entries) {
        expect(
          () => UploadItem.fromJson({..._itemJson(), key: value}),
          throwsFormatException,
          reason: key,
        );
      }
    });

    test('an error object without a string code is a FormatException', () {
      expect(
        () => UploadItem.fromJson({
          ..._itemJson(),
          'error': {'message': 'm'},
        }),
        throwsFormatException,
      );
      expect(
        () => UploadItem.fromJson({
          ..._itemJson(),
          'error': {'code': 'c', 'retryable': 'yes'},
        }),
        throwsFormatException,
      );
    });

    test('a non-object is a FormatException', () {
      expect(() => UploadItem.fromJson('item'), throwsFormatException);
      expect(() => UploadItem.fromJson(null), throwsFormatException);
    });
  });

  group('UploadHoldReason', () {
    test(
      'the wire names are exactly the CHECK list of upload_items.hold_reason',
      () {
        final sql = File('../backend/app/database/init.sql').readAsStringSync();
        final line = RegExp(
          r'^\s*hold_reason\s+TEXT\s+CHECK.*$',
          multiLine: true,
        ).firstMatch(sql)!.group(0)!;
        final list = RegExp(r'IN\s*\(([^)]*)\)').firstMatch(line)!.group(1)!;
        final server = {
          for (final m in RegExp(r"'([a-z_]+)'").allMatches(list)) m.group(1)!,
        };

        expect(server, isNotEmpty);
        expect({for (final r in UploadHoldReason.values) r.wire}, server);
        expect(UploadHoldReason.values.length, server.length);
      },
    );

    test('an item reads each reason, null when absent', () {
      for (final r in UploadHoldReason.values) {
        final item = UploadItem.fromJson({
          ..._itemJson(),
          'hold_reason': r.wire,
        });
        expect(item.holdReason, r);
      }
      expect(UploadItem.fromJson(_itemJson()).holdReason, isNull);
      expect(
        UploadItem.fromJson({..._itemJson(), 'hold_reason': null}).holdReason,
        isNull,
      );
    });

    test('an unknown reason reads as null with one debugPrint line', () {
      final lines = <String?>[];
      final saved = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) => lines.add(message);
      addTearDown(() => debugPrint = saved);

      final item = UploadItem.fromJson({
        ..._itemJson(),
        'hold_reason': 'something_new',
      });

      expect(item.holdReason, isNull);
      expect(lines, hasLength(1));
    });

    test('the same unknown reason parsed again leaves no second line', () {
      final lines = <String?>[];
      final saved = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) => lines.add(message);
      addTearDown(() => debugPrint = saved);

      for (var i = 0; i < 3; i++) {
        final item = UploadItem.fromJson({
          ..._itemJson(),
          'hold_reason': 'repeated_new_reason',
        });
        expect(item.holdReason, isNull);
      }
      expect(lines, [
        'Unknown upload hold reason ignored: repeated_new_reason',
      ]);

      UploadItem.fromJson({..._itemJson(), 'hold_reason': 'other_new_reason'});
      expect(lines, hasLength(2));
    });
  });

  group('UploadBatch', () {
    test('parses the fields of the server batch', () {
      final batch = UploadBatch.fromJson({..._batchJson(), 'label': 'Friday'});

      expect(batch.batchUuid, '22222222-2222-4222-8222-222222222222');
      expect(batch.label, 'Friday');
      expect(batch.itemCount, 2);
      expect(batch.stateCounts, {'allocated': 1, 'receiving': 1});
    });

    test('a state the client does not know is still counted', () {
      final batch = UploadBatch.fromJson({
        ..._batchJson(),
        'state_counts': {'allocated': 1, 'paused': 4},
      });

      expect(batch.stateCounts['paused'], 4);
    });

    test('a state count that is not an int is a FormatException', () {
      expect(
        () => UploadBatch.fromJson({
          ..._batchJson(),
          'state_counts': {'allocated': '1'},
        }),
        throwsFormatException,
      );
      expect(
        () => UploadBatch.fromJson({
          ..._batchJson(),
          'state_counts': [1],
        }),
        throwsFormatException,
      );
    });

    test('null label stays null; missing item_count is a FormatException', () {
      expect(UploadBatch.fromJson(_batchJson()).label, isNull);
      expect(
        () => UploadBatch.fromJson(_batchJson()..remove('item_count')),
        throwsFormatException,
      );
    });
  });

  group('UploadBatch tally and failed_imports', () {
    Map<String, dynamic> tallyJson() => {
      'imported': 1,
      'skipped': 2,
      'need_review': 3,
      'failed': 4,
      'waiting_to_check': 5,
      'queued': 6,
      'uploading': 7,
      'importing': 8,
      'cancelled': 9,
      'expired': 10,
    };

    test('the ten keys read into the tally', () {
      final batch = UploadBatch.fromJson({
        ..._batchJson(),
        'tally': tallyJson(),
      });
      expect(_countsOf(batch.tally!), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    });

    test('an absent tally is null', () {
      expect(UploadBatch.fromJson(_batchJson()).tally, isNull);
      expect(
        UploadBatch.fromJson({..._batchJson(), 'tally': null}).tally,
        isNull,
      );
      expect(UploadTally.fromJson('x'), isNull);
    });

    test(
      'a tally with a missing, negative or non-int key is null, never 0',
      () {
        expect(
          UploadBatch.fromJson({
            ..._batchJson(),
            'tally': tallyJson()..remove('failed'),
          }).tally,
          isNull,
        );
        expect(
          UploadBatch.fromJson({
            ..._batchJson(),
            'tally': tallyJson()..['failed'] = -1,
          }).tally,
          isNull,
        );
        expect(
          UploadBatch.fromJson({
            ..._batchJson(),
            'tally': tallyJson()..['failed'] = '4',
          }).tally,
          isNull,
        );
      },
    );

    test('+ adds field by field', () {
      final a = UploadTally.fromJson(tallyJson())!;
      expect(_countsOf(a + a), [2, 4, 6, 8, 10, 12, 14, 16, 18, 20]);
    });

    test(
      'failed_imports is read; absent, negative or not an int reads null',
      () {
        expect(
          UploadBatch.fromJson({
            ..._batchJson(),
            'failed_imports': 3,
          }).importFailed,
          3,
        );
        expect(
          UploadBatch.fromJson({
            ..._batchJson(),
            'failed_imports': 0,
          }).importFailed,
          0,
        );
        expect(UploadBatch.fromJson(_batchJson()).importFailed, isNull);
        expect(
          UploadBatch.fromJson({
            ..._batchJson(),
            'failed_imports': -1,
          }).importFailed,
          isNull,
        );
        expect(
          UploadBatch.fromJson({
            ..._batchJson(),
            'failed_imports': '3',
          }).importFailed,
          isNull,
        );
        expect(
          UploadBatch.fromJson(batchJson('b1', importFailed: 3)).importFailed,
          3,
        );
        expect(UploadBatch.fromJson(batchJson('b1')).importFailed, isNull);
      },
    );

    test('the hand-built answers have the keys the server lists', () {
      final item = {
        ..._itemJson(),
        'duplicate_check': null,
        'kind': null,
        'skipped_members': null,
        'detected_metadata': null,
        'tag_write_supported': null,
        'result_track_uuid': null,
        'result_revision': null,
        'duplicate_kind': null,
        'conflict_matches': null,
        'hold_reason': null,
      };
      final batch = {
        ..._batchJson(),
        'auto_import': false,
        'tally': tallyJson(),
        'failed_imports': 0,
      };
      expectAnswerKeys('UploadItemOut', item);
      expectAnswerKeys('UploadBatchOut', batch);
      expectAnswerKeys('UploadTallyOut', tallyJson());
      expect(UploadItem.fromJson(item).itemUuid, item['item_uuid']);
      expect(UploadBatch.fromJson(batch).tally!.total, 55);
    });
  });

  group('pages and allocation', () {
    test('a batch page carries the opaque cursor; null on the last page', () {
      final page = UploadBatchPage.fromJson({
        'batches': [_batchJson()],
        'next_after': 'eyJrIjpbMV19',
      });
      expect(page.batches, hasLength(1));
      expect(page.nextAfter, 'eyJrIjpbMV19');

      final last = UploadBatchPage.fromJson({
        'batches': <dynamic>[],
        'next_after': null,
      });
      expect(last.batches, isEmpty);
      expect(last.nextAfter, isNull);
    });

    test('an item page parses each item; a bad list is a FormatException', () {
      final page = UploadItemPage.fromJson({
        'items': [
          _itemJson(),
          {..._itemJson(), 'selection_index': 1},
        ],
        'next_after': null,
      });
      expect(page.items.map((i) => i.selectionIndex), [0, 1]);

      expect(
        () => UploadItemPage.fromJson({'items': 'x', 'next_after': null}),
        throwsFormatException,
      );
      expect(
        () => UploadItemPage.fromJson({'next_after': null}),
        throwsFormatException,
      );
      expect(
        () => UploadItemPage.fromJson({'items': <dynamic>[], 'next_after': 5}),
        throwsFormatException,
      );
    });

    test('the allocation answer carries its batch, and needs no more', () {
      final result = AllocationResult.fromJson({'batch': _batchJson()});

      expect(result.batch.itemCount, 2);
      expect(
        () => AllocationResult.fromJson({
          'items': [_itemJson()],
          'limits': <String, dynamic>{},
        }),
        throwsFormatException,
      );
    });
  });

  group('AllocationRequest', () {
    test('serializes snake_case; a null label is left out', () {
      final request = AllocationRequest(
        batchUuid: '22222222-2222-4222-8222-222222222222',
        items: const [
          AllocationItem(
            itemUuid: '11111111-1111-4111-8111-111111111111',
            filename: 'Song.flac',
            byteLength: 3,
            sha256: _sha,
          ),
        ],
      );

      expect(request.toJson(), {
        'batch_uuid': '22222222-2222-4222-8222-222222222222',
        'items': [
          {
            'item_uuid': '11111111-1111-4111-8111-111111111111',
            'filename': 'Song.flac',
            'byte_length': 3,
            'sha256': _sha,
          },
        ],
      });
    });

    test('a label is sent when present', () {
      final request = AllocationRequest(
        batchUuid: 'b',
        label: 'Friday',
        items: const [
          AllocationItem(
            itemUuid: 'i',
            filename: 'f',
            byteLength: 1,
            sha256: _sha,
          ),
        ],
      );

      expect(request.toJson()['label'], 'Friday');
    });

    test('the frozen body is stable: same request, same bytes', () {
      AllocationRequest make() => AllocationRequest(
        batchUuid: 'b',
        label: 'L',
        items: const [
          AllocationItem(
            itemUuid: 'i1',
            filename: 'a',
            byteLength: 1,
            sha256: _sha,
          ),
          AllocationItem(
            itemUuid: 'i2',
            filename: 'b',
            byteLength: 2,
            sha256: _sha,
          ),
        ],
      );

      expect(make().toFrozenJson(), make().toFrozenJson());
      expect(jsonDecode(make().toFrozenJson()), make().toJson());
    });

    test('the request never carries a local path', () {
      final request = AllocationRequest(
        batchUuid: 'b',
        items: const [
          AllocationItem(
            itemUuid: 'i',
            filename: 'Song.flac',
            byteLength: 1,
            sha256: _sha,
          ),
        ],
      );

      expect(request.toFrozenJson(), isNot(contains('/')));
    });
  });

  group('UploadUsage', () {
    Map<String, dynamic> usageJson() => {
      'library_bytes': 203984000000,
      'library_sizes_unknown': 2,
      'waiting_bytes': 1200000000,
      'limit_bytes': 214748364800,
      'waiting_to_check': 480,
      'background_paused': false,
      'queued_bytes': 2147483648,
      'review_expires_at': 1804000000,
    };

    test('reads when the files waiting for review expire, unknown when the '
        'answer gives no time', () {
      expect(UploadUsage.fromJson(usageJson()).reviewExpiresAt, 1804000000);
      expect(
        UploadUsage.fromJson(
          usageJson()..['review_expires_at'] = null,
        ).reviewExpiresAt,
        isNull,
      );
    });

    test('reads all seven fields', () {
      final usage = UploadUsage.fromJson(usageJson());

      expect(usage.queuedBytes, 2147483648);
      expect(usage.libraryBytes, 203984000000);
      expect(usage.librarySizesUnknown, 2);
      expect(usage.waitingBytes, 1200000000);
      expect(usage.waitingToCheck, 480);
      expect(usage.backgroundPaused, false);
      expect(usage.limit, isA<SizeLimitBytes>());
      expect((usage.limit as SizeLimitBytes).bytes, 214748364800);
    });

    test('a missing, negative or non-int count reads null, never 0', () {
      final json = usageJson()
        ..remove('library_bytes')
        ..['library_sizes_unknown'] = -1
        ..['waiting_bytes'] = '5'
        ..['waiting_to_check'] = 1.5;
      final usage = UploadUsage.fromJson(json);

      expect(usage.libraryBytes, isNull);
      expect(usage.librarySizesUnknown, isNull);
      expect(usage.waitingBytes, isNull);
      expect(usage.waitingToCheck, isNull);
    });

    test('queued_bytes absent, negative or not an int reads null, never 0', () {
      expect(
        UploadUsage.fromJson(usageJson()..remove('queued_bytes')).queuedBytes,
        isNull,
      );
      expect(
        UploadUsage.fromJson(usageJson()..['queued_bytes'] = -1).queuedBytes,
        isNull,
      );
      expect(
        UploadUsage.fromJson(usageJson()..['queued_bytes'] = '5').queuedBytes,
        isNull,
      );
    });

    test('limit_bytes null is no limit, absent is unknown', () {
      expect(
        UploadUsage.fromJson(usageJson()..['limit_bytes'] = null).limit,
        isA<SizeLimitNone>(),
      );
      expect(
        UploadUsage.fromJson(usageJson()..remove('limit_bytes')).limit,
        isA<SizeLimitUnknown>(),
      );
      expect(
        UploadUsage.fromJson(usageJson()..['limit_bytes'] = 0).limit,
        isA<SizeLimitUnknown>(),
      );
    });

    test('background_paused absent or not a boolean reads null', () {
      expect(
        UploadUsage.fromJson(
          usageJson()..remove('background_paused'),
        ).backgroundPaused,
        isNull,
      );
      expect(
        UploadUsage.fromJson(
          usageJson()..['background_paused'] = 1,
        ).backgroundPaused,
        isNull,
      );
      expect(
        UploadUsage.fromJson(
          usageJson()..['background_paused'] = true,
        ).backgroundPaused,
        true,
      );
    });

    test('the hand-built answer has the keys the server lists', () {
      expectAnswerKeys('UploadUsageOut', usageJson());
    });
  });
}
