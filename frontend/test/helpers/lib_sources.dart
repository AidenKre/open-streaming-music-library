import 'dart:convert';
import 'dart:io';

/// Every Dart file under `lib/` (generated ones too, so each caller decides
/// what to leave out), keyed by its lib-relative path (`ui/search_page.dart`)
/// and holding its raw text. Read from disk once per isolate, on first use;
/// the map cannot be changed.
Map<String, String> libSources() =>
    _sources ??= Map.unmodifiable(dartSourcesIn('lib/'));

Map<String, String>? _sources;

/// The text of every Dart file below [folder], which ends in a slash, by its
/// path from there.
Map<String, String> dartSourcesIn(String folder) => {
  for (final entity in Directory(folder).listSync(recursive: true))
    if (entity is File && entity.path.endsWith('.dart'))
      entity.path.substring(folder.length): entity.readAsStringSync(),
};

/// [source] without line comments, so docs that name a symbol don't count.
String sourceWithoutLineComments(String source) => const LineSplitter()
    .convert(source)
    .map((line) => line.replaceFirst(RegExp(r'//.*$'), ''))
    .join('\n');
