// The privacy manifest of the bundled SQLite framework: a build step puts it
// into CSQLite.framework, which ships none of its own.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/plist.dart';

const _sourceInIos = 'Runner/CSQLitePrivacyInfo.xcprivacy';
const _source = 'ios/$_sourceInIos';
const _appManifest = 'ios/Runner/PrivacyInfo.xcprivacy';
const _copy =
    r'${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}'
    '/CSQLite.framework/PrivacyInfo.xcprivacy';

String _project() =>
    File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();

String _match(String pattern) =>
    RegExp(pattern, dotAll: true).firstMatch(_project())!.group(1)!;

/// The manifests that are the repository's own, not those of fetched packages.
Iterable<String> _manifests(Directory folder) sync* {
  const fetched = {'ephemeral', 'Pods', '.symlinks', 'build'};
  for (final entry in folder.listSync(followLinks: false)) {
    if (entry is Directory) {
      if (!fetched.contains(entry.uri.pathSegments.reversed.elementAt(1))) {
        yield* _manifests(entry);
      }
    } else if (entry.path.endsWith('.xcprivacy')) {
      yield entry.path;
    }
  }
}

void main() {
  test('the Runner target runs the copy step after embedding, last', () {
    final phases = RegExp(r'/\* (.*?) \*/')
        .allMatches(
          _match(
            r'/\* Runner \*/ = \{\s*isa = PBXNativeTarget;.*?'
            r'buildPhases = \((.*?)\);',
          ),
        )
        .map((m) => m.group(1))
        .toList();
    expect(
      phases,
      containsAllInOrder([
        'Embed Frameworks',
        'Thin Binary',
        'Add SQLite Privacy Manifest',
      ]),
    );
    expect(phases.last, 'Add SQLite Privacy Manifest');
  });

  test('the step copies the source file into the framework', () {
    final step = _match(
      r'/\* Add SQLite Privacy Manifest \*/ = \{\s*'
      r'isa = PBXShellScriptBuildPhase;(.*?)\n\t\t\};',
    );
    expect(step, contains('"\${SRCROOT}/$_sourceInIos"'));
    expect(step, contains('"$_copy"'));
    expect(step, contains(r'cp \"$SCRIPT_INPUT_FILE_0\"'));
    expect(_project(), isNot(contains('CSQLitePrivacyInfo.xcprivacy in ')));
  });

  test('the source declares only file timestamps, for C617.1', () {
    expect(parsePlist(File(_source).readAsStringSync()), {
      'NSPrivacyTracking': false,
      'NSPrivacyTrackingDomains': <Object?>[],
      'NSPrivacyAccessedAPITypes': [
        {
          'NSPrivacyAccessedAPIType':
              'NSPrivacyAccessedAPICategoryFileTimestamp',
          'NSPrivacyAccessedAPITypeReasons': ['C617.1'],
        },
      ],
      'NSPrivacyCollectedDataTypes': <Object?>[],
    });
  });

  test('no manifest of the iPhone app names a disk-space category', () {
    final manifests = _manifests(Directory('ios')).toList();
    expect(manifests, unorderedEquals([_appManifest, _source]));
    for (final path in manifests) {
      expect(File(path).readAsStringSync(), isNot(contains('DiskSpace')));
    }
  });
}
