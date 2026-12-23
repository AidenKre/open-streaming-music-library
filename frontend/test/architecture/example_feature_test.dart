// The example feature that a new page is copied from, held to the rules of
// lib/ as if it were there.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';
import 'layering_rules.dart';
import 'source_tree.dart';

const _folder = 'test/templates/app/';

final _example = {
  for (final entry in Directory(_folder).listSync(recursive: true))
    if (entry is File && entry.path.endsWith('.dart'))
      entry.path.substring(_folder.length): entry.readAsStringSync(),
};

void main() {
  test('the example feature follows every rule of lib/', () {
    final lib = SourceTree({...libSources(), ..._example}, package: 'frontend');

    expect([
      for (final rule in layeringRules(lib)) ...rule.offencesIn(lib),
    ], isEmpty);
    // The rules for a view model look only at the classes that are one, and
    // no rule sees an import that leads nowhere.
    expect(
      viewModelFiles(lib),
      contains('features/example/viewmodel/example_view_model.dart'),
    );
    expect(
      viewModelFiles(lib),
      isNot(contains('features/example/example.dart')),
    );
    expect([
      for (final path in _example.keys)
        for (final target in lib.files[path]!.targets)
          if (!target.contains(':') && !lib.files.containsKey(target))
            '$path imports $target',
    ], isEmpty);
    expect(
      lib.files['scenarios/features/example_scenarios.dart']!.imports,
      contains('scenarios/fakes/sample_library.dart'),
    );
  });
}
