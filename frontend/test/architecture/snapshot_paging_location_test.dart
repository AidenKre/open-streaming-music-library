import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

const _old = 'ui/snapshot_paging_controller.dart';
const _new = 'services/snapshot_paging_controller.dart';

const _importers = [
  'ui/listening_stats/listening_ranking_controller.dart',
  'ui/feed/see_all_recents_controller.dart',
];

final _directive = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

/// The lib-relative targets of the directives of the file at [path].
List<String> _targets(String path) {
  final base = Uri.file('/lib/$path');
  return [
    for (final m in _directive.allMatches(libSources()[path]!))
      if (m.group(1)!.startsWith('package:frontend/'))
        m.group(1)!.substring('package:frontend/'.length)
      else if (!m.group(1)!.contains(':'))
        base.resolve(m.group(1)!).path.substring('/lib/'.length),
  ];
}

/// The debug-only scenario code opens real pages, and nothing imports it
/// (scenario_isolation_test.dart), so it opens no path from the model to ui/.
bool _isDebugScenarioCode(String path) =>
    path == 'scenario_main.dart' || path.startsWith('scenarios/');

void main() {
  test('the old paging file is gone and both importers use the model one', () {
    final sources = libSources();
    expect(sources.keys, isNot(contains(_old)));
    expect([
      for (final path in sources.keys)
        if (_targets(path).contains(_old)) path,
    ], isEmpty);
    for (final path in _importers) {
      expect(_targets(path), contains(_new), reason: path);
    }
    final declaration = RegExp(r'\bclass SnapshotPagingController\b');
    expect(
      [
        for (final MapEntry(:key, :value) in sources.entries)
          if (declaration.hasMatch(value)) key,
      ],
      [_new],
    );
  });

  test('the paging base is in the model, which imports nothing from ui', () {
    final paths = libSources().keys;
    expect(paths, contains(_new));
    expect([
      for (final path in paths)
        if (!path.startsWith('ui/') &&
            !path.startsWith('features/') &&
            path != 'main.dart' &&
            !_isDebugScenarioCode(path))
          for (final target in _targets(path))
            if (target.startsWith('ui/')) '$path: $target',
    ], isEmpty);
  });
}
