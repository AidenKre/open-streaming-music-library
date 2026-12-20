// The layering rules on features/ and ui/design: each is shown to catch
// offending files in a temporary tree, then held on the real lib/.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'layering_rules.dart';

const _page = 'features/album/view/album_page.dart';
const _row = 'features/album/view/parts/row.dart';
const _public = 'features/album/album.dart';
const _publicViewModel = 'features/album/album_viewmodel.dart';
const _viewModel = 'features/album/viewmodel/album_view_model.dart';
const _nestedViewModel = 'features/album/viewmodel/parts/state.dart';
const _loose = 'features/album/helpers.dart';

late Directory _lib;

void write(String path, [List<String> directives = const []]) {
  File('${_lib.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync('${directives.join('\n')}\n');
}

/// A file at [path] importing each of [targets] (lib-relative).
void importing(String path, List<String> targets) =>
    write(path, [for (final t in targets) "import 'package:frontend/$t';"]);

List<LayeringViolation> offences(String file, List<String> targets) => [
  for (final target in targets) (file: file, target: target),
];

void main() {
  setUp(() => _lib = Directory.systemTemp.createTempSync('layering'));
  tearDown(() => _lib.deleteSync(recursive: true));

  _viewsGroup();
  _viewModelsGroup();
  _designGroup();
  _publicFilesGroup();
  _shellGroup();
  _emptyTreeTest();
  _libGroup();
}

void _viewsGroup() {
  group('views', () {
    const forbidden = [
      'providers/a.dart',
      'repositories/b.dart',
      'services/c.dart',
      'database/database.dart',
      'api/api_client.dart',
      'playback/queue_player.dart',
      'ui/widgets/track_tile.dart',
      'ui/session_controller.dart',
      'ui/shell/app_shell.dart',
      'main.dart',
    ];

    test('catches every target outside what a view may import', () {
      for (final file in [_page, _row, _public, _loose]) {
        importing(file, forbidden);
      }

      final scan = scanLayering(LayeringRule.views, _lib);

      expect(
        scan.violations,
        unorderedEquals([
          for (final file in [_page, _row, _public, _loose])
            ...offences(file, forbidden),
        ]),
      );
      expect(scan.files, unorderedEquals([_page, _row, _public, _loose]));
    });

    test('sees relative, double-quoted, export and conditional forms', () {
      write(_page, [
        "import '../../../providers/a.dart';",
        'import "../../../repositories/b.dart" show B;',
        "export 'package:frontend/services/c.dart';",
        "import 'package:frontend/models/d.dart'",
        "    if (dart.library.io) 'package:frontend/database/e.dart';",
      ]);

      expect(
        scanLayering(LayeringRule.views, _lib).violations,
        unorderedEquals(
          offences(_page, [
            'providers/a.dart',
            'repositories/b.dart',
            'services/c.dart',
            'database/e.dart',
          ]),
        ),
      );
    });

    test('allows its view model, models, ui/design, ui/common, features '
        'and packages', () {
      write(_page, [
        "import 'dart:async';",
        "import 'package:flutter/widgets.dart';",
        "import 'package:flutter_riverpod/flutter_riverpod.dart';",
        "import 'package:frontend/models/ui/track_ui.dart';",
        "import 'package:frontend/models/app/toast.dart';",
        "import 'package:frontend/ui/design/box.dart';",
        "import 'package:frontend/ui/common/row.dart';",
        "import '../viewmodel/album_view_model.dart';",
        "import '../album_viewmodel.dart';",
        "import 'parts/row.dart';",
        "import '../../search/search.dart';",
        "import '../../search/search_viewmodel.dart';",
        "// import 'package:frontend/providers/a.dart';",
      ]);
      importing(_viewModel, ['providers/a.dart']);
      importing('features/album/view/x.g.dart', ['providers/a.dart']);

      final scan = scanLayering(LayeringRule.views, _lib);

      expect(scan.violations, isEmpty);
      expect(scan.files, [_page]);
    });
  });
}

void _viewModelsGroup() {
  group('view models', () {
    const forbidden = [
      'ui/design/box.dart',
      'ui/common/row.dart',
      'ui/session_controller.dart',
      'main.dart',
      'features/album/view/album_page.dart',
      'features/album/album.dart',
      'features/search/search.dart',
      'features/search/viewmodel/search_view_model.dart',
      'features/search/view/search_page.dart',
    ];
    const files = [_viewModel, _nestedViewModel, _publicViewModel];

    test('catches views, ui/ and all of another feature but its view-model '
        'file', () {
      for (final file in files) {
        importing(file, forbidden);
      }

      final scan = scanLayering(LayeringRule.viewModels, _lib);

      expect(
        scan.violations,
        unorderedEquals([
          for (final file in files) ...offences(file, forbidden),
        ]),
      );
      expect(scan.files, unorderedEquals(files));
    });

    test('allows the model, models/app and view-model files', () {
      write(_viewModel, [
        "import 'dart:async';",
        "import 'package:riverpod/riverpod.dart';",
        "import 'package:frontend/models/app/toast.dart';",
        "import 'package:frontend/models/ui/track_ui.dart';",
        "import 'package:frontend/providers/a.dart';",
        "import 'package:frontend/repositories/b.dart';",
        "import 'package:frontend/services/c.dart';",
        "import 'package:frontend/database/database.dart';",
        "import 'package:frontend/playback/queue_player.dart';",
        "import 'parts/state.dart';",
        "import '../album_viewmodel.dart';",
        "import '../../search/search_viewmodel.dart';",
      ]);
      importing(_page, ['ui/design/box.dart']);

      final scan = scanLayering(LayeringRule.viewModels, _lib);

      expect(scan.violations, isEmpty);
      expect(scan.files, [_viewModel]);
    });
  });
}

void _designGroup() {
  group('design', () {
    const tokens = 'ui/design/tokens.dart';
    const rain = 'ui/design/effects/rain.dart';
    const forbidden = [
      'models/ui/track_ui.dart',
      'providers/a.dart',
      'ui/common/row.dart',
      'ui/shell/app_shell.dart',
      'ui/widgets/track_tile.dart',
      'features/album/album.dart',
    ];

    test('catches anything above it', () {
      importing(tokens, forbidden);
      importing(rain, forbidden);

      final scan = scanLayering(LayeringRule.design, _lib);

      expect(
        scan.violations,
        unorderedEquals([
          ...offences(tokens, forbidden),
          ...offences(rain, forbidden),
        ]),
      );
      expect(scan.files, unorderedEquals([tokens, rain]));
    });

    test('allows its own files and packages', () {
      write(rain, [
        "import 'dart:math';",
        "import 'package:flutter/widgets.dart';",
        "import '../tokens.dart';",
        "import 'package:frontend/ui/design/box.dart';",
      ]);
      importing('ui/common/row.dart', ['models/ui/track_ui.dart']);

      final scan = scanLayering(LayeringRule.design, _lib);

      expect(scan.violations, isEmpty);
      expect(scan.files, [rain]);
    });
  });
}

void _publicFilesGroup() {
  group('public files', () {
    const forbidden = [
      'features/search/view/search_page.dart',
      'features/search/viewmodel/search_view_model.dart',
      'features/search/helpers.dart',
      'features/search/album_viewmodel.dart',
      'features/albums/view/albums_page.dart',
    ];
    const files = [_page, _public, _viewModel, _publicViewModel, _loose];

    test("catches another feature's files other than its public two", () {
      for (final file in files) {
        importing(file, forbidden);
      }

      final scan = scanLayering(LayeringRule.publicFiles, _lib);

      expect(
        scan.violations,
        unorderedEquals([
          for (final file in files) ...offences(file, forbidden),
        ]),
      );
      expect(scan.files, unorderedEquals(files));
    });

    test('allows its own files and public files of others', () {
      importing(_page, [
        'features/album/view/parts/row.dart',
        'features/album/viewmodel/album_view_model.dart',
        'features/search/search.dart',
        'features/search/search_viewmodel.dart',
        'ui/design/box.dart',
      ]);
      importing('ui/shell/app.dart', [forbidden.first]);

      final scan = scanLayering(LayeringRule.publicFiles, _lib);

      expect(scan.violations, isEmpty);
      expect(scan.files, [_page]);
    });
  });
}

void _shellGroup() {
  group('shell', () {
    const files = [_page, _public, _viewModel, _publicViewModel, _loose];
    const forbidden = ['ui/shell/app_shell.dart', 'ui/shell/frame/bar.dart'];

    test('catches a feature file importing the shell', () {
      for (final file in files) {
        importing(file, forbidden);
      }

      final scan = scanLayering(LayeringRule.shell, _lib);

      expect(
        scan.violations,
        unorderedEquals([
          for (final file in files) ...offences(file, forbidden),
        ]),
      );
      expect(scan.files, unorderedEquals(files));
    });

    test('allows the shell to be imported from outside features/', () {
      importing(_page, ['ui/design/box.dart']);
      importing('main.dart', forbidden);
      importing('ui/shell/app.dart', forbidden);

      final scan = scanLayering(LayeringRule.shell, _lib);

      expect(scan.violations, isEmpty);
      expect(scan.files, [_page]);
    });
  });
}

void _emptyTreeTest() {
  test('a tree without features/ or ui/design scans as empty', () {
    importing('models/a.dart', ['providers/a.dart']);

    for (final rule in LayeringRule.values) {
      final scan = scanLayering(rule, _lib);
      expect(scan.files, isEmpty, reason: rule.name);
      expect(scan.violations, isEmpty, reason: rule.name);
    }
  });
}

void _libGroup() {
  group('lib/', () {
    for (final rule in LayeringRule.values) {
      test('passes the ${rule.name} rule', () {
        expect(scanLayering(rule, Directory('lib')).violations, isEmpty);
      });

      // Empty until the folder's first file lands; the temporary trees above
      // show the rule reaching files.
      test('is scanned in full by the ${rule.name} rule', () {
        expect(
          scanLayering(rule, Directory('lib')).files,
          unorderedEquals(_covered(rule)),
        );
      });
    }
  });
}

/// The files of the real lib/ that [rule] covers, from a walk of its own.
Iterable<String> _covered(LayeringRule rule) {
  final folder = Directory(
    rule == LayeringRule.design ? 'lib/ui/design' : 'lib/features',
  );
  if (!folder.existsSync()) return const [];
  final viewModel = RegExp(
    r'^features/([^/]+)/(viewmodel/|\1_viewmodel\.dart)',
  );
  return [
    for (final file in folder.listSync(recursive: true).whereType<File>())
      if (file.path.endsWith('.dart') && !file.path.endsWith('.g.dart'))
        file.path.substring('lib/'.length),
  ].where(
    (path) => switch (rule) {
      LayeringRule.views => !viewModel.hasMatch(path),
      LayeringRule.viewModels => viewModel.hasMatch(path),
      _ => true,
    },
  );
}
