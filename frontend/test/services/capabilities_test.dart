import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/capabilities.dart';

const _desktop = {
  TargetPlatform.macOS,
  TargetPlatform.windows,
  TargetPlatform.linux,
};

void _expectAnswers(Capabilities answers, {required bool desktop}) {
  expect(answers.offersAddFolder, desktop, reason: 'offersAddFolder');
  expect(answers.supportsHover, desktop, reason: 'supportsHover');
  expect(answers.supportsRightClick, desktop, reason: 'supportsRightClick');
  expect(answers.supportsDockedQueue, desktop, reason: 'supportsDockedQueue');
}

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  group('capabilitiesFor', () {
    for (final platform in TargetPlatform.values) {
      test('answers for ${platform.name}', () {
        _expectAnswers(
          capabilitiesFor(platform),
          desktop: _desktop.contains(platform),
        );
      });
    }

    test('answers for the platform passed in, not the one it runs on', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      _expectAnswers(capabilitiesFor(TargetPlatform.macOS), desktop: true);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      _expectAnswers(capabilitiesFor(TargetPlatform.iOS), desktop: false);
    });
  });

  group('capabilitiesProvider', () {
    for (final platform in [TargetPlatform.macOS, TargetPlatform.iOS]) {
      test('answers for a device running ${platform.name}', () {
        debugDefaultTargetPlatformOverride = platform;
        _expectAnswers(
          ProviderContainer.test().read(capabilitiesProvider),
          desktop: _desktop.contains(platform),
        );
      });
    }
  });
}
