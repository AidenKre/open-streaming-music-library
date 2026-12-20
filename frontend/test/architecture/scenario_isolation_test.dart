// The scenario code is debug-only: the release app cannot reach it, and it
// stands on fake data sources, never on a view model of its own.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

bool _isScenarioCode(String path) =>
    path == 'scenario_main.dart' || path.startsWith('scenarios/');

final _directive = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

/// The lib-relative files [path] imports, exports or takes as parts.
Iterable<String> _targets(String path) sync* {
  final base = Uri.file('/lib/$path');
  for (final match in _directive.allMatches(libSources()[path] ?? '')) {
    final uri = match.group(1)!;
    if (uri.startsWith('package:frontend/')) {
      yield uri.substring('package:frontend/'.length);
    } else if (!uri.contains(':')) {
      yield base.resolve(uri).path.substring('/lib/'.length);
    }
  }
}

Set<String> _reachedFrom(String entry) {
  final seen = <String>{entry};
  final todo = [entry];
  while (todo.isNotEmpty) {
    for (final target in _targets(todo.removeLast())) {
      if (seen.add(target)) todo.add(target);
    }
  }
  return seen;
}

List<String> _scenarioFiles() =>
    libSources().keys.where(_isScenarioCode).toList();

void main() {
  _reachTests();
  _contentTests();
}

void _reachTests() {
  test('the release app cannot reach the scenario code', () {
    expect(libSources().keys, contains('scenario_main.dart'));
    expect(_reachedFrom('scenario_main.dart'), containsAll(_scenarioFiles()));
    final release = _reachedFrom('main.dart');
    expect(release, contains('ui/startup_gate.dart'));
    expect(release.where(_isScenarioCode), isEmpty);
  });

  test('only the debug entry point leads into the scenario code', () {
    expect(_targets('scenario_main.dart').where(_isScenarioCode), isNotEmpty);
    final offenders = [
      for (final path in libSources().keys)
        if (!_isScenarioCode(path))
          for (final target in _targets(path))
            if (_isScenarioCode(target)) '$path: $target',
    ];
    expect(offenders, isEmpty);
  });
}

void _contentTests() {
  const forbidden = {
    'network': r'package:http/|ApiClient\(|HttpClient\(',
    'storage':
        r'dart:io|package:drift|AppDatabase|shared_preferences|path_provider|'
        r'flutter_secure_storage|package:sqlite3',
    'clock': r'DateTime\.now|DateTime\.timestamp|SystemClock|Stopwatch\(',
    'its own view model':
        r'(implements|extends|with)\s+\w*(Controls|Commands|Controller|'
        r'ViewModel)\b',
  };

  test('the scenario code uses no real I/O and no view model of its own', () {
    final files = _scenarioFiles();
    expect(files, contains('scenarios/runner.dart'));
    final offenders = [
      for (final path in files)
        for (final MapEntry(key: what, value: pattern) in forbidden.entries)
          if (RegExp(
            pattern,
          ).hasMatch(sourceWithoutLineComments(libSources()[path]!)))
            '$path: $what',
    ];
    expect(offenders, isEmpty);
  });
}
