// The typed feature-block parser.
//  * one optional block per feature with an integer `version`; an absent
//    block means unsupported; `history` is one of these blocks;
//  * `uploads: {version: 1, limits: {...}}` with the effective limits the
//    server advertises (names mirror backend `UploadLimitsInfo`);
//  * unknown blocks and unknown fields are tolerated;
//  * a block that is malformed where the client needs it (version missing,
//    not an int, < 1; uploads without a `limits` object) makes THAT feature
//    unavailable, never a crash, never another feature;
//  * a limit that is missing or not a non-negative int is unknown (null):
//    never 0, never unlimited; 0 itself is a known value;
//  * the one exception is `max_file_bytes`: the key present with null is no
//    limit, an int of at least 1 is a limit, anything else is unknown.
//  * `auth` and `server` stay out of the parser.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';

import '../helpers/answer_keys.dart';

/// The block as the backend sends it (`UploadLimitsInfo`, six fields), with
/// independent sample values.
Map<String, Object?> _limitsBlock() => {
  'max_files_per_batch': 100,
  'max_file_bytes': 262144000,
  'max_batch_bytes': 2147483648,
  'max_archive_entries': 1000,
  'max_compression_ratio': 100,
  'receives_per_device': 4,
};

Map<String, Object?> _uploads({
  Object? version = 1,
  Object? limits,
  Object? audioExtensions,
}) => {
  'version': version,
  'limits': limits ?? _limitsBlock(),
  if (audioExtensions != null) 'audio_extensions': audioExtensions,
};

void main() {
  group('history block', () {
    test('version 1 is the history feature', () {
      final f = FeatureBlocks.fromJson({
        'history': {'version': 1},
      });
      expect(f.history, isNotNull);
      expect(f.history!.version, 1);
    });

    test('absent, malformed or below 1 is unsupported', () {
      for (final json in <Map<String, Object?>>[
        {},
        {'history': null},
        {'history': true},
        {'history': 1},
        {'history': {}},
        {
          'history': {'version': '1'},
        },
        {
          'history': {'version': 1.0},
        },
        {
          'history': {'version': 0},
        },
        {
          'history': {'version': -1},
        },
      ]) {
        expect(FeatureBlocks.fromJson(json).history, isNull, reason: '$json');
      }
    });

    test('unknown fields in the block are tolerated', () {
      final f = FeatureBlocks.fromJson({
        'history': {
          'version': 2,
          'future_field': {'x': 1},
        },
      });
      expect(f.history!.version, 2);
    });
  });

  group('uploads block', () {
    test('parses version and every advertised limit', () {
      final json = _uploads(audioExtensions: ['flac', 'mp3']);
      expectAnswerKeys('UploadLimitsInfo', _limitsBlock());
      expectAnswerKeys('UploadsCapabilities', {...json});
      final f = FeatureBlocks.fromJson({'uploads': json});
      final u = f.uploads!;
      expect(u.version, 1);
      final l = u.limits;
      expect(l.maxFilesPerBatch, 100);
      expect(l.maxFileBytes, isA<SizeLimitBytes>());
      expect((l.maxFileBytes as SizeLimitBytes).bytes, 262144000);
      expect(l.maxBatchBytes, 2147483648);
      expect(l.receivesPerDevice, 4);
      expect(u.audioExtensions, ['flac', 'mp3']);
    });

    test('max_file_bytes: null is no limit, absent or malformed is unknown, '
        'an int of at least 1 is a limit', () {
      SizeLimit read(Map<String, Object?> limits) => FeatureBlocks.fromJson({
        'uploads': _uploads(limits: limits),
      }).uploads!.limits.maxFileBytes;

      expect(read({'max_file_bytes': null}), isA<SizeLimitNone>());
      expect(read({'max_files_per_batch': 100}), isA<SizeLimitUnknown>());
      for (final bad in <Object>[0, -1, '5', 1.5, true]) {
        expect(
          read({'max_file_bytes': bad}),
          isA<SizeLimitUnknown>(),
          reason: '$bad',
        );
      }
      final five = read({'max_file_bytes': 5});
      expect(five, isA<SizeLimitBytes>());
      expect((five as SizeLimitBytes).bytes, 5);
    });

    test('audio_extensions is a list of strings, null when absent or '
        'malformed', () {
      List<String>? read(Map<String, Object?> block) =>
          FeatureBlocks.fromJson({'uploads': block}).uploads!.audioExtensions;

      expect(read(_uploads()), isNull);
      expect(read(_uploads(audioExtensions: 'flac')), isNull);
      expect(read(_uploads(audioExtensions: ['flac', 3])), isNull);
      expect(read(_uploads(audioExtensions: <String>[])), isEmpty);
      expect(read(_uploads(audioExtensions: ['flac', 'ogg'])), ['flac', 'ogg']);
    });

    test('a missing limit is unknown (null), not 0 and not unlimited', () {
      final f = FeatureBlocks.fromJson({
        'uploads': _uploads(limits: {'max_files_per_batch': 100}),
      });
      final l = f.uploads!.limits;
      expect(l.maxFilesPerBatch, 100);
      expect(l.maxFileBytes, isA<SizeLimitUnknown>());
      expect(l.receivesPerDevice, isNull);
    });

    test('a limit of the wrong type, negative or 0 is unknown', () {
      final f = FeatureBlocks.fromJson({
        'uploads': _uploads(
          limits: {
            'max_files_per_batch': 0,
            'max_file_bytes': -1,
            'max_batch_bytes': -1,
            'receives_per_device': 0,
          },
        ),
      });
      final l = f.uploads!.limits;
      expect(l.maxFilesPerBatch, isNull);
      expect(l.maxFileBytes, isA<SizeLimitUnknown>());
      expect(l.maxBatchBytes, isNull);
      expect(l.receivesPerDevice, isNull);
    });

    test('a limit of the wrong type is unknown, not read as a number', () {
      final l = FeatureBlocks.fromJson({
        'uploads': _uploads(
          limits: {
            'max_files_per_batch': '100',
            'max_file_bytes': '500',
            'max_batch_bytes': 1.5,
            'receives_per_device': true,
          },
        ),
      }).uploads!.limits;
      expect(l.maxFilesPerBatch, isNull);
      expect(l.maxFileBytes, isA<SizeLimitUnknown>());
      expect(l.maxBatchBytes, isNull);
      expect(l.receivesPerDevice, isNull);
    });

    test('a limit of 0 is unknown', () {
      final l = FeatureBlocks.fromJson({
        'uploads': _uploads(
          limits: {
            'max_files_per_batch': 0,
            'max_batch_bytes': 0,
            'receives_per_device': 0,
          },
        ),
      }).uploads!.limits;
      expect(l.maxFilesPerBatch, isNull);
      expect(l.maxBatchBytes, isNull);
      expect(l.receivesPerDevice, isNull);
      final one = FeatureBlocks.fromJson({
        'uploads': _uploads(limits: {'receives_per_device': 1}),
      }).uploads!.limits;
      expect(one.receivesPerDevice, 1);
    });

    test('unknown limits and fields are tolerated', () {
      final f = FeatureBlocks.fromJson({
        'uploads': {
          'version': 1,
          'something_new': [1, 2],
          'limits': {'max_files_per_batch': 7, 'future_limit': 3},
        },
      });
      expect(f.uploads!.limits.maxFilesPerBatch, 7);
    });

    test(
      'malformed where the client needs it: that feature is unavailable',
      () {
        for (final json in <Map<String, Object?>>[
          {},
          {'uploads': true},
          {'uploads': null},
          {
            'uploads': {'limits': _uploads()['limits']},
          }, // no version
          {'uploads': _uploads(version: '1')},
          {'uploads': _uploads(version: 0)},
          {
            'uploads': {'version': 1},
          }, // no limits object
          {
            'uploads': {'version': 1, 'limits': <dynamic>[]},
          },
          {
            'uploads': {'version': 1, 'limits': 5},
          },
        ]) {
          expect(FeatureBlocks.fromJson(json).uploads, isNull, reason: '$json');
        }
      },
    );

    test('a broken uploads block does not take history with it', () {
      final f = FeatureBlocks.fromJson({
        'history': {'version': 1},
        'uploads': {'version': 'x'},
      });
      expect(f.uploads, isNull);
      expect(f.history, isNotNull);
    });
  });

  // `library_tools: {version, server_delete, duplicate_review}`, always sent
  // by the server. A flag that is missing or not a bool is unknown: the
  // block is malformed and only this feature is unavailable (unknown is
  // never read as false).
  group('library_tools block', () {
    test('the 8A.1 block parses with both flags', () {
      final f = FeatureBlocks.fromJson({
        'library_tools': {
          'version': 1,
          'server_delete': true,
          'duplicate_review': false,
        },
      });
      final t = f.libraryTools!;
      expect(t.version, 1);
      expect(t.serverDelete, isTrue);
      expect(t.duplicateReview, isFalse);
    });

    test(
      'the switch turned off is a present block with serverDelete false',
      () {
        final t = FeatureBlocks.fromJson({
          'library_tools': {
            'version': 1,
            'server_delete': false,
            'duplicate_review': true,
          },
        }).libraryTools!;
        expect(t.serverDelete, isFalse);
        expect(t.duplicateReview, isTrue);
      },
    );

    test('unknown fields are tolerated; a later version is kept', () {
      final t = FeatureBlocks.fromJson({
        'library_tools': {
          'version': 3,
          'server_delete': true,
          'duplicate_review': true,
          'bulk_edit': {'x': 1},
        },
      }).libraryTools!;
      expect(t.version, 3);
    });

    test('absent or malformed: only library tools is unavailable', () {
      for (final block in <Object?>[
        null,
        true,
        1,
        <String, Object?>{},
        {'server_delete': true, 'duplicate_review': true}, // no version
        {'version': '1', 'server_delete': true, 'duplicate_review': true},
        {'version': 0, 'server_delete': true, 'duplicate_review': true},
        {'version': 1, 'duplicate_review': true}, // flag missing
        {'version': 1, 'server_delete': true}, // flag missing
        {'version': 1, 'server_delete': 'true', 'duplicate_review': false},
        {'version': 1, 'server_delete': 1, 'duplicate_review': false},
        {'version': 1, 'server_delete': false, 'duplicate_review': null},
      ]) {
        final f = FeatureBlocks.fromJson({
          'history': {'version': 1},
          'library_tools': block,
        });
        expect(f.libraryTools, isNull, reason: '$block');
        expect(f.history, isNotNull, reason: 'history survives $block');
      }
    });

    test('the block parses from the cached JSON map', () {
      final back = AppInfo.fromJson({
        'library_tools': {
          'version': 1,
          'server_delete': true,
          'duplicate_review': false,
        },
      }).features.libraryTools!;
      expect(back.version, 1);
      expect(back.serverDelete, isTrue);
      expect(back.duplicateReview, isFalse);
    });
  });

  group('AppInfo', () {
    test('carries the parsed blocks; unknown blocks are ignored', () {
      final info = AppInfo.fromJson({
        'entities': <dynamic, dynamic>{},
        'history': {'version': 1},
        'uploads': _uploads(),
        'library_tools': {'version': 1, 'server_delete': true},
        'auth': {'version': 1, 'signup_enabled': false},
        'server': {'instance_id': 'x'},
      });
      expect(info.features.history!.version, 1);
      expect(info.features.uploads!.limits.receivesPerDevice, 4);
      expect(info.supportsHistory, isTrue);
    });

    test('an old server without the blocks has no features', () {
      final info = AppInfo.fromJson({'entities': <dynamic, dynamic>{}});
      expect(info.features.history, isNull);
      expect(info.features.uploads, isNull);
      expect(info.supportsHistory, isFalse);
    });

    test('the blocks parse from the cached JSON map', () {
      final back = AppInfo.fromJson({
        'history': {'version': 1},
        'uploads': _uploads(limits: {'receives_per_device': 1}),
      });
      expect(back.features.history!.version, 1);
      expect(back.features.uploads!.version, 1);
      expect(back.features.uploads!.limits.receivesPerDevice, 1);
      expect(
        back.features.uploads!.limits.maxFileBytes,
        isA<SizeLimitUnknown>(),
        reason: 'an unknown limit stays unknown through the cache',
      );
    });
  });
}
