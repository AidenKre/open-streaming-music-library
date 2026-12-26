import 'dart:io';

import 'lib_sources.dart';

/// The Android app's main manifest without its comments.
String readAndroidManifest() => File(
  'android/app/src/main/AndroidManifest.xml',
).readAsStringSync().replaceAll(RegExp('<!--.*?-->', dotAll: true), '');

/// The opening `<application …>` tag of [manifest], or null.
String? applicationTag(String manifest) =>
    RegExp(r'<application\b[^>]*>').firstMatch(manifest)?.group(0);

/// The value of `android:[name]` in [tag], or null when absent.
String? androidAttribute(String tag, String name) => RegExp(
  'android:${RegExp.escape(name)}\\s*=\\s*"([^"]*)"',
).firstMatch(tag)?.group(1);

/// The texts of the Android app's Kotlin files without their comments.
List<String> readKotlinSources() => [
  for (final file in Directory(
    'android/app/src/main/kotlin',
  ).listSync(recursive: true).whereType<File>())
    if (file.path.endsWith('.kt'))
      sourceWithoutLineComments(
        file.readAsStringSync().replaceAll(
          RegExp(r'/\*.*?\*/', dotAll: true),
          '',
        ),
      ),
];
