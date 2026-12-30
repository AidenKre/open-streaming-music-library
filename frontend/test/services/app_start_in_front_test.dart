// Whether the app counts as in front before the system has said so.
import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/devices.dart';

const _devices = {
  'Android': androidDevice,
  'iOS': iPhoneDevice,
  'macOS': macDevice,
  'Windows': windowsDevice,
  'Linux': linuxDevice,
};

void main() {
  test('a start of which the system has said nothing is in front on every '
      'device but Android', () {
    expect(
      {
        for (final MapEntry(key: name, value: device) in _devices.entries)
          name: _startsInFront(device, null),
      },
      {
        'Android': false,
        'iOS': true,
        'macOS': true,
        'Windows': true,
        'Linux': true,
      },
    );
  });

  test('a start after the system has said how the app is goes by that', () {
    expect(_startsInFront(androidDevice, AppLifecycleState.resumed), isTrue);
    expect(_startsInFront(androidDevice, AppLifecycleState.inactive), isFalse);
    expect(_startsInFront(macDevice, AppLifecycleState.inactive), isTrue);
    expect(_startsInFront(macDevice, AppLifecycleState.hidden), isFalse);
  });
}

bool _startsInFront(Capabilities device, AppLifecycleState? said) =>
    ProviderContainer.test(
      overrides: [
        capabilitiesProvider.overrideWithValue(device),
        appLifecycleAtStartProvider.overrideWithValue(said),
      ],
    ).read(appIsInFrontProvider);
