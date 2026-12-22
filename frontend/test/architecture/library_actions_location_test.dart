// The library action layer is model code: it lives in services/, once, and
// the old view-side file is gone and named by no import.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';
import 'layering_rules.dart';
import 'source_tree.dart';

const _oldTarget = 'ui/library_actions.dart';
const _newPath = 'services/library_actions.dart';

/// Every Dart file under test/, by its path from the app's root.
final _testSources = SourceTree({
  for (final f in Directory('test').listSync(recursive: true))
    if (f is File && f.path.endsWith('.dart'))
      f.path.replaceAll(r'\', '/'): f.readAsStringSync(),
}, package: 'frontend');

void main() {
  test('the old ui/ file is gone and the model file exists', () {
    expect(File('lib/$_oldTarget').existsSync(), isFalse);
    expect(File('lib/$_newPath').existsSync(), isTrue);
  });

  test('nothing in lib/ or test/ imports or exports the old file', () {
    final offenders = [
      for (final tree in [appSources, _testSources])
        for (final file in tree.files.values)
          if (file.targets.any(
            (target) => target == _oldTarget || target == 'lib/$_oldTarget',
          ))
            file.path,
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
      appSources.files[_newPath]!.targets.where((t) => t.startsWith('ui/')),
      isEmpty,
    );
  });
}
