// The library action layer is model code: it lives in services/, once, and
// the old view-side file is gone and named by no import.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

const _oldTarget = 'ui/library_actions.dart';
const _newPath = 'services/library_actions.dart';

final _directive = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

/// The targets of every directive in [source], a file at repository path
/// [path] (from the app's root), as paths from that root.
Iterable<String> _targets(String path, String source) sync* {
  for (final m in _directive.allMatches(source)) {
    final uri = m.group(1)!;
    if (uri.startsWith('package:frontend/')) {
      yield 'lib/${uri.substring('package:frontend/'.length)}';
    } else if (!uri.contains(':')) {
      yield Uri.file('/$path').resolve(uri).path.substring(1);
    }
  }
}

Map<String, String> _appAndTestSources() => {
  for (final MapEntry(:key, :value) in libSources().entries) 'lib/$key': value,
  for (final f in Directory('test').listSync(recursive: true))
    if (f is File && f.path.endsWith('.dart'))
      f.path.replaceAll(r'\', '/'): f.readAsStringSync(),
};

void main() {
  test('the old ui/ file is gone and the model file exists', () {
    expect(File('lib/$_oldTarget').existsSync(), isFalse);
    expect(File('lib/$_newPath').existsSync(), isTrue);
  });

  test('nothing in lib/ or test/ imports or exports the old file', () {
    final offenders = [
      for (final MapEntry(:key, :value) in _appAndTestSources().entries)
        if (_targets(key, value).contains('lib/$_oldTarget')) key,
    ];
    expect(offenders, isEmpty);
  });

  for (final MapEntry(key: name, value: declaration) in {
    'LibraryActionControls': r'\bclass\s+LibraryActionControls\b',
    'LibraryActions': r'\bclass\s+LibraryActions\b',
    'libraryActionsProvider': r'\bfinal\s+libraryActionsProvider\b',
  }.entries) {
    test('$name is declared once, in the model file', () {
      final declaredIn = [
        for (final MapEntry(:key, :value) in libSources().entries)
          for (final _ in RegExp(declaration).allMatches(value)) key,
      ];
      expect(declaredIn, [_newPath]);
    });
  }

  test('the model file imports and exports nothing from ui/', () {
    expect(
      _targets(
        'lib/$_newPath',
        libSources()[_newPath]!,
      ).where((t) => t.startsWith('lib/ui/')),
      isEmpty,
    );
  });
}
