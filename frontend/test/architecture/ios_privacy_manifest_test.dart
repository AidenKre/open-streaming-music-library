// The app's privacy manifest: what it declares, and that the Xcode project
// copies it into the app. A file that is only in the folder is not shipped.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/plist.dart';

const _manifest = 'ios/Runner/PrivacyInfo.xcprivacy';

Map<String, Object?> _accessed(String category, List<String> reasons) => {
  'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategory$category',
  'NSPrivacyAccessedAPITypeReasons': reasons,
};

Map<String, Object?> _collected(String type) => {
  'NSPrivacyCollectedDataType': 'NSPrivacyCollectedDataType$type',
  'NSPrivacyCollectedDataTypeLinked': true,
  'NSPrivacyCollectedDataTypeTracking': false,
  'NSPrivacyCollectedDataTypePurposes': [
    'NSPrivacyCollectedDataTypePurposeAppFunctionality',
  ],
};

void main() {
  test('declares exactly these APIs, data types and no tracking', () {
    expect(parsePlist(File(_manifest).readAsStringSync()), {
      'NSPrivacyTracking': false,
      'NSPrivacyTrackingDomains': <Object?>[],
      'NSPrivacyAccessedAPITypes': [
        _accessed('FileTimestamp', ['C617.1', '3B52.1']),
        _accessed('UserDefaults', ['CA92.1']),
      ],
      'NSPrivacyCollectedDataTypes': [
        _collected('UserID'),
        _collected('AudioData'),
        _collected('ProductInteraction'),
        _collected('OtherUserContent'),
      ],
    });
  });

  test('the Runner target copies it into the app', () {
    final project = File(
      'ios/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();
    String match(String pattern) =>
        RegExp(pattern, dotAll: true).firstMatch(project)!.group(1)!;

    final file = match(
      r'([0-9A-F]{24}) /\* PrivacyInfo\.xcprivacy \*/ = '
      r'\{isa = PBXFileReference;[^}]*path = PrivacyInfo\.xcprivacy;',
    );
    final buildFile = match(
      r'([0-9A-F]{24}) /\* PrivacyInfo\.xcprivacy in Resources \*/ = '
      '\\{isa = PBXBuildFile; fileRef = $file ',
    );
    final runnerGroup = match(
      r'/\* Runner \*/ = \{\s*isa = PBXGroup;\s*children = \(([^)]*)\)',
    );
    expect(runnerGroup, contains(file));

    final resources = match(
      r'/\* Runner \*/ = \{\s*isa = PBXNativeTarget;.*?'
      r'([0-9A-F]{24}) /\* Resources \*/',
    );
    expect(
      match(
        '$resources /\\* Resources \\*/ = \\{\\s*'
        r'isa = PBXResourcesBuildPhase;.*?files = \(([^)]*)\)',
      ),
      contains(buildFile),
    );
  });
}
