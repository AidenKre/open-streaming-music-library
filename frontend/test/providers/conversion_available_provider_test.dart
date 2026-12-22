import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_service.dart';

import '../helpers/lib_sources.dart';
import '../helpers/test_container.dart';
import '../helpers/test_offline.dart';

const _capabilities = ConversionCapabilities(
  targets: [
    ConversionTargetInfo(codec: 'aac', isLossless: false),
    ConversionTargetInfo(codec: 'flac', isLossless: true),
  ],
  bitratePresets: [320, 256],
);

const _convertOn = AppInfo(
  entities: {
    'track': EntityInfo(actions: ['convert']),
  },
  conversion: _capabilities,
);

const _convertOff = AppInfo(
  entities: {'track': EntityInfo()},
  conversion: _capabilities,
);

const _onlyFlacTarget = AppInfo(
  entities: {
    'track': EntityInfo(actions: ['convert']),
  },
  conversion: ConversionCapabilities(
    targets: [ConversionTargetInfo(codec: 'flac', isLossless: true)],
  ),
);

Future<ProviderContainer> _scope({
  bool offline = false,
  AppInfo info = _convertOn,
  CodecSupport codecs = const CodecSupport.unknown(),
}) async {
  final container = testContainer(
    offline: offline,
    overrides: [
      appInfoProvider.overrideWith((ref) async => info),
      codecSupportProvider.overrideWithValue(codecs),
    ],
  );
  await readTestProvider(container, appInfoProvider);
  return container;
}

bool _offered(ProviderContainer container, String? codec) {
  final provider = conversionAvailableProvider(codec);
  container.listen(provider, (_, _) {});
  return container.read(provider);
}

void main() {
  _offlineTests();
  _codecTests();
  _capabilityTests();
  _definitionTests();
}

void _offlineTests() {
  group('offline', () {
    test('not offered offline, with or without a track codec', () async {
      final container = await _scope(offline: true);

      expect(_offered(container, 'mp3'), isFalse);
      expect(_offered(container, null), isFalse);
    });

    test('follows the offline flag while it is watched', () async {
      final container = await _scope();
      final offline =
          container.read(offlineModeProvider.notifier) as TestOffline;
      expect(_offered(container, 'mp3'), isTrue);

      offline.set(true);
      expect(_offered(container, 'mp3'), isFalse);

      offline.set(false);
      expect(_offered(container, 'mp3'), isTrue);
    });
  });
}

void _codecTests() {
  group('codec support', () {
    test('offered for a codec this device cannot play', () async {
      const codecs = CodecSupport({AudioCodecFamily.mp3});
      final container = await _scope(codecs: codecs);

      for (final codec in ['flac', 'alac']) {
        expect(codecs.canDecode(codec), isFalse, reason: codec);
        expect(_offered(container, codec), isTrue, reason: codec);
      }
      expect(_offered(container, 'mp3'), isTrue);
    });

    test('offered for every codec when support is unknown', () async {
      final container = await _scope();

      expect(_offered(container, 'mp3'), isTrue);
      expect(_offered(container, 'alac'), isTrue);
      expect(_offered(container, null), isTrue);
    });
  });
}

void _capabilityTests() {
  group('capability', () {
    test('not offered without the convert action', () async {
      final container = await _scope(info: _convertOff);

      expect(_offered(container, 'mp3'), isFalse);
      expect(_offered(container, null), isFalse);
    });

    test('not offered when no target is allowed for the codec', () async {
      final container = await _scope(info: _onlyFlacTarget);

      expect(_offered(container, 'flac'), isFalse);
      expect(_offered(container, 'mp3'), isTrue);
    });

    test('not offered until the capabilities are loaded', () async {
      final answer = Completer<AppInfo>();
      final container = testContainer(
        offline: false,
        overrides: [appInfoProvider.overrideWith((ref) => answer.future)],
      );
      expect(_offered(container, 'mp3'), isFalse);

      answer.complete(_convertOn);
      await container.read(appInfoProvider.future);

      expect(_offered(container, 'mp3'), isTrue);
    });
  });
}

void _definitionTests() {
  group('one definition', () {
    test('answers as canConvertTrack, the only reader of the action', () async {
      for (final offline in [false, true]) {
        for (final info in [_convertOn, _convertOff, _onlyFlacTarget]) {
          await _expectAnswersAsRule(offline: offline, info: info);
        }
      }
      final sources = libSources();
      expect(
        sources['providers/conversion_available_provider.dart'],
        contains('canConvertTrack('),
      );
      expect(
        [
          for (final entry in sources.entries)
            if (sourceWithoutLineComments(entry.value).contains("'convert'"))
              entry.key,
        ],
        ['services/conversion/conversion_service.dart'],
      );
    });
  });
}

Future<void> _expectAnswersAsRule({
  required bool offline,
  required AppInfo info,
}) async {
  final container = await _scope(offline: offline, info: info);
  for (final codec in ['mp3', 'flac', null]) {
    expect(
      _offered(container, codec),
      canConvertTrack(isOffline: offline, appInfo: info, codec: codec),
      reason: 'offline $offline, codec $codec',
    );
  }
}
