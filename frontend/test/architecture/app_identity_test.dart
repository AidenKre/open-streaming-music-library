// The released iOS app's name and bundle identifier are fixed from the first
// upload, and development builds must stay a separate app.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_name.dart';

import '../helpers/plist.dart';

const _name = 'Aiden Music';
const _bundleId = 'com.aidenkre.aidenmusic';
const _devName = 'Aiden Music Dev';
const _devBundleId = 'com.aidenkre.aidenmusic.dev';
const _localNetwork = 'Aiden Music connects to a music server on your network.';

Map<String, Object?> _plist(String path) =>
    parsePlist(File(path).readAsStringSync())! as Map<String, Object?>;

/// The body of the project object [id].
String _object(String project, String id) => RegExp(
  '^\t\t$id (?:/\\*.*?\\*/ )?= \\{\n(.*?)\n\t\t\\};',
  multiLine: true,
  dotAll: true,
).firstMatch(project)!.group(1)!;

/// The one value the build settings [settings] give [key], without quotes.
String _setting(String settings, String key) => RegExp(
  '^\t+$key = "?(.*?)"?;\$',
  multiLine: true,
).allMatches(settings).single.group(1)!;

void main() {
  test('the name constant is the app name', () {
    expect(appName, _name);
  });

  test('the iOS Info.plist names the app', () {
    final plist = _plist('ios/Runner/Info.plist');
    expect(plist['CFBundleDisplayName'], r'$(APP_DISPLAY_NAME)');
    expect(plist['CFBundleName'], r'$(APP_DISPLAY_NAME)');
    expect(plist['CFBundleIdentifier'], r'$(PRODUCT_BUNDLE_IDENTIFIER)');
  });

  test('each Runner configuration has its own bundle ID and name', () {
    final project = File(
      'ios/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();
    final list = RegExp(
      r'([0-9A-F]{24}) /\* Build configuration list for PBXNativeTarget '
      r'"Runner" \*/ = \{',
    ).firstMatch(project)!.group(1)!;
    final configurations = RegExp(
      r'([0-9A-F]{24}) /\*',
    ).allMatches(_object(project, list)).map((m) => m.group(1)!).toList();

    expect(configurations, hasLength(3));
    final identities = <String, (String, String)>{};
    for (final id in configurations) {
      final settings = _object(project, id);
      identities[_setting(settings, 'name')] = (
        _setting(settings, 'PRODUCT_BUNDLE_IDENTIFIER'),
        _setting(settings, 'APP_DISPLAY_NAME'),
      );
      expect(settings, isNot(contains('INFOPLIST_KEY_CFBundleDisplayName')));
    }
    expect(identities, {
      'Release': (_bundleId, _name),
      'Debug': (_devBundleId, _devName),
      'Profile': (_devBundleId, _devName),
    });
  });

  for (final path in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
    test('$path says why the app uses the local network', () {
      expect(_plist(path)['NSLocalNetworkUsageDescription'], _localNetwork);
    });
  }

  test('iPhone is upright only and iPad turns all four ways', () {
    final plist = _plist('ios/Runner/Info.plist');
    expect(plist['UISupportedInterfaceOrientations'], [
      'UIInterfaceOrientationPortrait',
    ]);
    expect(
      plist['UISupportedInterfaceOrientations~ipad'],
      unorderedEquals([
        'UIInterfaceOrientationPortrait',
        'UIInterfaceOrientationPortraitUpsideDown',
        'UIInterfaceOrientationLandscapeLeft',
        'UIInterfaceOrientationLandscapeRight',
      ]),
    );
  });
}
