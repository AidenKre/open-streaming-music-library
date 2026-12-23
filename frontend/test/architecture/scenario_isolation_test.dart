// What the rows for the scenario code in layering_rules.dart cannot say.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';
import 'layering_rules.dart';

final _scenarioFiles = [
  for (final file in appSources.files.values)
    if (scenarioCode.holds(file.path)) file,
];

void main() {
  test('scenario_main.dart reaches every scenario file', () {
    final reached = {'scenario_main.dart'};
    final todo = [...reached];
    while (todo.isNotEmpty) {
      final file = appSources.files[todo.removeLast()];
      todo.addAll((file?.targets ?? const {}).where(reached.add));
    }

    final paths = [for (final file in _scenarioFiles) file.path];
    expect(paths, contains('scenarios/runner.dart'));
    expect(reached, containsAll(paths));
  });

  // The old controllers and their interfaces are known by name alone.
  test('no scenario class stands in for a controller or a view model', () {
    final name = RegExp(r'(Controls|Commands|Controller|ViewModel)$');

    expect([
      for (final file in _scenarioFiles)
        for (final type in file.classes)
          for (final base in [...type.supertypes, ...type.interfaces])
            if (name.hasMatch(base.name))
              '${file.path}: ${type.name} is a ${base.name}',
    ], isEmpty);
  });

  test('the scenario code opens no connection or database and reads no '
      'clock', () {
    final calls = RegExp(
      r'ApiClient\(|HttpClient\(|AppDatabase|'
      r'DateTime\.now|DateTime\.timestamp|SystemClock|Stopwatch\(',
    );

    expect([
      for (final file in _scenarioFiles)
        for (final match in calls.allMatches(
          sourceWithoutLineComments(libSources()[file.path]!),
        ))
          '${file.path}: ${match[0]}',
    ], isEmpty);
  });
}
