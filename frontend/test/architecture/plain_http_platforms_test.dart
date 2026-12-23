// This pins the plain-HTTP settings of the three platform files; changing any
// of them fails here. On Apple they govern system loads such as the audio
// player's; the app's own requests are limited by its address rule.
//
// - Android: `android:usesCleartextTraffic="true"` on the main manifest's
//   application element. A `networkSecurityConfig` would replace that
//   attribute on Android 7 and later, so none is set, and no other source
//   set's manifest (debug, profile, or any later build type or flavor,
//   merged over the main one) sets either.
// - iOS: no `NSAppTransportSecurity` entry at all, so no exception.
// - macOS: App Transport Security holds exactly one exception each for
//   `localhost`, `127.0.0.1` and `::1` (this computer), each with only
//   `NSExceptionAllowsInsecureHTTPLoads` = true, and no other key.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/plist.dart';

const _androidMain = 'android/app/src/main/AndroidManifest.xml';

/// Every source set's manifest except the main one (debug, profile, and any
/// build type or flavor added later).
List<String> _androidOverlays() => [
  for (final dir in Directory('android/app/src').listSync())
    if (dir is Directory &&
        File('${dir.path}/AndroidManifest.xml').existsSync())
      '${dir.path}/AndroidManifest.xml',
]..removeWhere((p) => p.endsWith('/main/AndroidManifest.xml'));
const _thisComputerOnly = {
  'NSExceptionDomains': {
    'localhost': {'NSExceptionAllowsInsecureHTTPLoads': true},
    '127.0.0.1': {'NSExceptionAllowsInsecureHTTPLoads': true},
    '::1': {'NSExceptionAllowsInsecureHTTPLoads': true},
  },
};

/// The opening `<application …>` tag of [manifest], or null.
String? _applicationTag(String manifest) =>
    RegExp(r'<application\b[^>]*>').firstMatch(manifest)?.group(0);

/// The value of `android:[name]` in [tag], or null when absent.
String? _androidAttribute(String tag, String name) => RegExp(
  'android:${RegExp.escape(name)}\\s*=\\s*"([^"]*)"',
).firstMatch(tag)?.group(1);

Map<String, Object?> _plist(String path) =>
    parsePlist(File(path).readAsStringSync())! as Map<String, Object?>;

void main() {
  group('Android', () {
    late String manifest;
    setUp(() => manifest = File(_androidMain).readAsStringSync());

    test('the main manifest allows plain HTTP app-wide', () {
      final tag = _applicationTag(manifest);
      expect(tag, isNotNull);
      expect(_androidAttribute(tag!, 'usesCleartextTraffic'), 'true');
    });

    test('no network security config replaces that setting', () {
      expect(manifest.contains('networkSecurityConfig'), isFalse);
    });

    test('the overlay manifests are found', () {
      expect(
        _androidOverlays(),
        containsAll([
          'android/app/src/debug/AndroidManifest.xml',
          'android/app/src/profile/AndroidManifest.xml',
        ]),
      );
    });

    for (final path in _androidOverlays()) {
      test('$path does not override it', () {
        final overlay = File(path).readAsStringSync();
        expect(overlay.contains('usesCleartextTraffic'), isFalse);
        expect(overlay.contains('networkSecurityConfig'), isFalse);
      });
    }
  });

  test('iOS has no App Transport Security exception', () {
    expect(
      _plist('ios/Runner/Info.plist').keys,
      isNot(contains('NSAppTransportSecurity')),
    );
  });

  test('macOS allows plain HTTP to this computer only', () {
    expect(
      _plist('macos/Runner/Info.plist')['NSAppTransportSecurity'],
      _thisComputerOnly,
    );
  });

  test('the readers see a change', () {
    expect(
      _androidAttribute(
        _applicationTag(
          '<manifest><application android:usesCleartextTraffic="false" '
          'android:label="x"></application></manifest>',
        )!,
        'usesCleartextTraffic',
      ),
      'false',
    );
    expect(
      parsePlist(
        '<plist version="1.0"><dict><key>a</key><dict><key>b</key><dict>'
        '<key>c</key><false/></dict></dict></dict></plist>',
      ),
      {
        'a': {
          'b': {'c': false},
        },
      },
    );
    expect(parsePlist('<plist version="1.0"><dict></dict></plist>'), isEmpty);
  });
}
