// That every scenario file is reached, and what the scenario code may put in
// the place of the app's own classes.
import 'package:flutter_test/flutter_test.dart';

import 'layering_rules.dart';
import 'source_tree.dart';

const _viewModel = 'features/album/viewmodel/album_view_model.dart';
const _public = 'features/album/album_viewmodel.dart';

/// What the rules find in a lib/ of these files, as `<file> <what it does>`.
List<String> _offences(Map<String, String> sources) {
  final lib = SourceTree(sources, package: 'frontend');
  return [
    for (final rule in layeringRules(lib))
      for (final offence in rule.offencesIn(lib))
        '${offence.file} ${offence.does}',
  ];
}

final _scenarioFiles = [
  for (final file in appSources.files.values)
    if (scenarioCode.holds(file.path)) file,
];

void main() {
  _standInTests();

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
}

void _standInTests() {
  const fake = 'scenarios/fakes/album_fakes.dart';
  final app = {
    _viewModel:
        'abstract interface class AlbumCommands {}'
        'class AlbumViewModel extends ViewModel<int>'
        ' implements AlbumCommands {}'
        'final state = NotifierProvider<AlbumViewModel, int>(make);'
        'final commands = Provider<AlbumCommands>(read);',
    _public: "export 'viewmodel/album_view_model.dart';",
    'ui/browse_controller.dart':
        'abstract interface class BrowseControls {}'
        'class BrowseController implements BrowseControls {}',
    'ui/shell/app_root.dart': 'abstract interface class DestinationOpener {}',
    'models/app/navigation.dart':
        'abstract interface class NavigationCommands {}'
        'class Navigation extends Notifier implements NavigationCommands {}'
        'final commands = Provider<NavigationCommands>(read);',
    'services/library_actions.dart':
        'abstract interface class LibraryActionControls {}'
        'class LibraryActions implements LibraryActionControls {}',
  };
  final imports = [
    for (final path in app.keys)
      if (path != _viewModel) "import 'package:frontend/$path';",
  ].join();

  test('no scenario class stands in for a controller or a view model', () {
    for (final (header, original) in [
      ('implements AlbumViewModel', 'AlbumViewModel of $_viewModel'),
      ('implements AlbumCommands', 'AlbumCommands of $_viewModel'),
      (
        'implements BrowseControls',
        'BrowseControls of ui/browse_controller.dart',
      ),
      (
        'extends BrowseController',
        'BrowseController of ui/browse_controller.dart',
      ),
      (
        'implements NavigationCommands',
        'NavigationCommands of models/app/navigation.dart',
      ),
    ]) {
      expect(_offences({...app, fake: '$imports class A $header {}'}), [
        '$fake declares A, a stand-in for $original',
      ]);
    }
  });

  test('a scenario fakes the opener of screens and a service whole, without '
      'the code of the real one', () {
    expect(
      _offences({
        ...app,
        fake:
            '$imports class A implements DestinationOpener {}'
            'class B implements LibraryActionControls {}',
      }),
      isEmpty,
    );
    expect(
      _offences({...app, fake: '$imports class B extends LibraryActions {}'}),
      [
        '$fake declares B, which runs the code of LibraryActions of '
            'services/library_actions.dart',
      ],
    );
  });
}
