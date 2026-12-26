import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/services/app_info_service.dart';

void main() {
  group('AppInfo.fromJson', () {
    test('parses entities, fields, and actions', () {
      final info = AppInfo.fromJson({
        'entities': {
          'track': {
            'fields': [
              {
                'key': 'title',
                'label': 'Title',
                'valueType': 'text',
                'editable': true,
              },
              {
                'key': 'year',
                'label': 'Year',
                'valueType': 'year',
                'editable': true,
              },
            ],
            'actions': <dynamic>[],
          },
        },
      });

      final track = info.entity('track')!;
      expect(track.fields.map((f) => f.key), ['title', 'year']);
      expect(track.fields[1].valueType, 'year');
      expect(track.actions, isEmpty);
    });

    test('parses the conversion block', () {
      final info = AppInfo.fromJson({
        'entities': {
          'track': {
            'fields': <dynamic>[],
            'actions': ['convert'],
          },
        },
        'conversion': {
          'targets': [
            {'codec': 'aac', 'is_lossless': false},
            {'codec': 'flac', 'is_lossless': true},
          ],
          'bitrate_presets': [320, 256, 192, 128],
        },
      });

      expect(info.conversion.targets.map((t) => t.codec), ['aac', 'flac']);
      expect(info.conversion.targets[1].isLossless, isTrue);
      expect(info.conversion.bitratePresets, [320, 256, 192, 128]);
      expect(info.entity('track')!.actions, ['convert']);
    });

    test('missing conversion block defaults to empty capabilities', () {
      final info = AppInfo.fromJson({'entities': <dynamic, dynamic>{}});
      expect(info.conversion.targets, isEmpty);
      expect(info.conversion.bitratePresets, isEmpty);
    });

    test('conversion block parses from a JSON map', () {
      final back = ConversionCapabilities.fromJson({
        'targets': [
          {'codec': 'mp3', 'is_lossless': false},
          {'codec': 'alac', 'is_lossless': true},
        ],
        'bitrate_presets': [320, 192],
      });
      expect(back.targets.map((t) => t.codec), ['mp3', 'alac']);
      expect(back.targets.map((t) => t.isLossless), [false, true]);
      expect(back.bitratePresets, [320, 192]);
    });
  });

  group('AppInfo.fromJson with a malformed entry', () {
    test('a malformed conversion target leaves the feature blocks live and '
        'drops conversion', () {
      final info = AppInfo.fromJson({
        'entities': {
          'track': {'fields': <dynamic>[], 'actions': <dynamic>[]},
        },
        'conversion': {
          'targets': [
            {'codec': 'aac', 'is_lossless': 'no'},
          ],
          'bitrate_presets': [320],
        },
        'history': {'version': 1},
      });

      expect(info.conversion.targets, isEmpty);
      expect(info.conversion.bitratePresets, isEmpty);
      expect(info.features.history, isNotNull);
      expect(info.entity('track'), isNotNull);
    });

    test('a malformed entity is dropped and the others and the feature '
        'blocks stay', () {
      final info = AppInfo.fromJson({
        'entities': {
          'album': {'fields': 'title', 'actions': <dynamic>[]},
          'track': {
            'fields': [
              {'key': 'title', 'label': 'Title', 'valueType': 'text'},
            ],
            'actions': <dynamic>[],
          },
        },
        'history': {'version': 1},
      });

      expect(info.entity('album'), isNull);
      expect(info.entity('track')!.fields.map((f) => f.key), ['title']);
      expect(info.features.history, isNotNull);
    });

    test('an entities or conversion value that is not an object reads as '
        'absent', () {
      final info = AppInfo.fromJson({
        'entities': [1, 2],
        'conversion': 'aac',
        'history': {'version': 1},
      });

      expect(info.entities, isEmpty);
      expect(info.conversion.targets, isEmpty);
      expect(info.features.history, isNotNull);
    });
  });

  group('ConversionCapabilities.allowedFor', () {
    const capabilities = ConversionCapabilities(
      targets: [
        ConversionTargetInfo(codec: 'aac', isLossless: false),
        ConversionTargetInfo(codec: 'alac', isLossless: true),
        ConversionTargetInfo(codec: 'flac', isLossless: true),
        ConversionTargetInfo(codec: 'mp3', isLossless: false),
      ],
      bitratePresets: [320, 256, 192, 128],
    );

    test('excludes only the lossless-same-codec no-op', () {
      final allowed = capabilities.allowedFor('flac');
      expect(allowed.map((t) => t.codec), ['aac', 'alac', 'mp3']);
    });

    test('lossy same-codec is NOT excluded (warn-only, not blocked)', () {
      final allowed = capabilities.allowedFor('mp3');
      expect(allowed.map((t) => t.codec), contains('mp3'));
    });

    test('a source codec outside the target list excludes nothing', () {
      final allowed = capabilities.allowedFor('wav');
      expect(allowed.length, capabilities.targets.length);
    });

    test('a null source codec returns every target', () {
      final allowed = capabilities.allowedFor(null);
      expect(allowed.length, capabilities.targets.length);
    });
  });

  group('editableFieldsFor', () {
    test('default advertises the nine track tag fields', () {
      final fields = editableFieldsFor(defaultAppInfo(), 'track');
      expect(fields.map((f) => f.key), [
        'title',
        'artist',
        'album',
        'album_artist',
        'year',
        'date',
        'genre',
        'track_number',
        'disc_number',
      ]);
    });

    test('intrinsic audio fields are locked even if advertised editable', () {
      // A (hypothetical) server that advertises bitrate_kbps as editable must
      // still not surface it — the client safety lock wins.
      final info = AppInfo.fromJson({
        'entities': {
          'track': {
            'fields': [
              {
                'key': 'title',
                'label': 'Title',
                'valueType': 'text',
                'editable': true,
              },
              {
                'key': 'bitrate_kbps',
                'label': 'Bitrate',
                'valueType': 'int',
                'editable': true,
              },
            ],
            'actions': <dynamic>[],
          },
        },
      });
      expect(editableFieldsFor(info, 'track').map((f) => f.key), ['title']);
    });

    test('non-editable advertised fields are excluded', () {
      final info = AppInfo.fromJson({
        'entities': {
          'track': {
            'fields': [
              {
                'key': 'title',
                'label': 'Title',
                'valueType': 'text',
                'editable': false,
              },
            ],
            'actions': <dynamic>[],
          },
        },
      });
      expect(editableFieldsFor(info, 'track'), isEmpty);
    });

    test('unknown entity yields no fields', () {
      expect(editableFieldsFor(defaultAppInfo(), 'album'), isEmpty);
    });
  });

  group('isLosslessCodec', () {
    test('classifies source codecs', () {
      for (final c in ['flac', 'alac', 'wav', 'pcm_s16le', 'PCM_S24LE']) {
        expect(isLosslessCodec(c), isTrue, reason: c);
      }
      for (final c in ['aac', 'mp3', 'opus', 'vorbis']) {
        expect(isLosslessCodec(c), isFalse, reason: c);
      }
      expect(isLosslessCodec('weird'), isNull);
      expect(isLosslessCodec(null), isNull);
    });
  });

  group('isDownloadedAudioUnchanged', () {
    bool same(String? oldCodec, String? codec, double? oldKbps, double? kbps) =>
        isDownloadedAudioUnchanged(
          downloadedCodec: oldCodec,
          codec: codec,
          downloadedBitrateKbps: oldKbps,
          bitrateKbps: kbps,
        );

    test('the same codec matches with bitrates within 1 kbps, a lossless one '
        'too', () {
      expect(same('FLAC', 'flac', 600, 950), isFalse);
      expect(same('FLAC', 'flac', 899, 899.7), isTrue);
      expect(same('mp3', 'mp3', 319, 319.9), isTrue);
      expect(same('mp3', 'mp3', 318, 319.5), isFalse);
      expect(same('mp3', 'aac', 320, 320), isFalse);
    });

    test('a missing codec or bitrate never matches', () {
      expect(same('flac', 'flac', null, null), isFalse);
      expect(same('flac', 'flac', 900, null), isFalse);
      expect(same(null, 'flac', 900, 900), isFalse);
      expect(same('flac', null, 900, 900), isFalse);
      expect(same('mp3', 'mp3', null, 320), isFalse);
      expect(
        same('weird', 'weird', 320, 320),
        isTrue,
        reason: 'same codec, bitrates within 1 kbps',
      );
      expect(same('weird', 'weird', null, 320), isFalse);
    });
  });
}
