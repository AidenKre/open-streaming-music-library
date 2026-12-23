import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads every font in the app's asset bundle, each under its family in
/// `pubspec.yaml`. Until then a test draws every letter as a square, so a test
/// that measures text or reads a painted picture calls this first: in
/// `setUpAll`, or inside `tester.runAsync`. A loaded font lasts as long as the
/// test process.
Future<void> loadAppFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final families = await appFontFiles();
  for (final MapEntry(key: family, value: files) in families.entries) {
    final loader = FontLoader(family);
    for (final file in files) {
      loader.addFont(Future.value(file));
    }
    await loader.load();
  }
}

/// The font files in the app's asset bundle, by family.
Future<Map<String, List<ByteData>>> appFontFiles() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json'))
          as List<dynamic>;
  return {
    for (final entry in manifest.cast<Map<String, dynamic>>())
      entry['family'] as String: [
        for (final font in entry['fonts'] as List<dynamic>)
          await rootBundle.load((font as Map)['asset'] as String),
      ],
  };
}
