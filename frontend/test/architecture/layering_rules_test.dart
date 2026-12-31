// The app's layering table: each rule is shown to catch files that break it in
// a made-up lib/, then the real lib/ is held to all of them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'import_rules.dart';
import 'layering_rules.dart';
import 'source_tree.dart';

const _page = 'features/album/view/album_page.dart';
const _routes = 'features/album/album.dart';
const _viewModel = 'features/album/viewmodel/album_view_model.dart';
const _publicViewModel = 'features/album/album_viewmodel.dart';
const _sharedRow = 'ui/common/track_row.dart';

/// A view model called [name]ViewModel with its commands interface and its two
/// providers.
String _viewModelOf(String name, {String state = 'int'}) =>
    '''
abstract interface class ${name}Commands {}
class ${name}ViewModel extends ViewModel<$state> implements ${name}Commands {}
final state = NotifierProvider<${name}ViewModel, $state>(${name}ViewModel.new);
final commands = Provider<${name}Commands>((ref) => ref.watch(state.notifier));
''';

/// A second feature, for the first to import.
final _search = {
  'features/search/search.dart': "export 'view/search_page.dart';",
  'features/search/search_viewmodel.dart':
      "export 'viewmodel/search_view_model.dart';",
  'features/search/view/search_page.dart':
      "import 'package:flutter/widgets.dart';",
  'features/search/viewmodel/search_view_model.dart': _viewModelOf('Search'),
};

String _importing(Iterable<String> targets) =>
    [for (final target in targets) "import 'package:frontend/$target';"].join();

/// Packages for files, the network and databases.
const _ioPackages = [
  'dart:io',
  'package:drift/drift.dart',
  'package:file/file.dart',
  'package:file_selector/file_selector.dart',
  'package:flutter_cache_manager/flutter_cache_manager.dart',
  'package:flutter_secure_storage/flutter_secure_storage.dart',
  'package:http/http.dart',
  'package:path_provider/path_provider.dart',
  'package:shared_preferences/shared_preferences.dart',
  'package:sqlite3/sqlite3.dart',
];

final _ioExports = [for (final uri in _ioPackages) "export '$uri';"].join();

/// Expects one offence for each of [_ioPackages] that [file] imports, and for
/// each that it exports.
void _expectNoIoPackages(String file) {
  for (final word in ['import', 'export']) {
    expect(_offences({file: _ioExports.replaceAll('export', word)}), [
      for (final uri in _ioPackages) '$file ${word}s $uri',
    ]);
  }
}

const _offences = layeringOffences;

void main() {
  _viewTests();
  _viewModelTests();
  _viewModelFilesTests();
  _viewModelShapeTests();
  _viewModelElsewhereTests();
  _stateTypesTests();
  _fileLengthTests();
  _baseClassTests();
  _featureBoundaryTests();
  _designLayerTests();
  _readyMadeLookTests();
  _viewNameTests();
  _viewNumberTests();
  _featureCodeTests();
  _platformTests();
  _apiClientTests();
  _sharedWidgetTests();
  _lowerLayerTests();
  _playbackTests();
  _scenarioTests();
  _scenarioCodeTests();
  _soleImporterTests();
  _shellTests();
  _oldPageTests();
  _libTests();
}

void _viewTests() {
  const forbidden = [
    'providers/a.dart',
    'repositories/b.dart',
    'services/c.dart',
    'database/database.dart',
    'api/api_client.dart',
    'playback/queue_player.dart',
    'ui/widgets/track_tile.dart',
    'ui/session_controller.dart',
    'ui/shell/shell_chrome.dart',
    'main.dart',
  ];

  test('a view imports nothing of the model, the shell or the old pages', () {
    for (final view in [_page, _routes, 'features/album/view/parts/row.dart']) {
      _expectNoIoPackages(view);
      expect(_offences({view: _importing(forbidden)}), [
        for (final target in forbidden) '$view imports $target',
      ]);
    }
  });

  test('a view exports none of it either', () {
    expect(_offences({_page: "export 'package:frontend/services/c.dart';"}), [
      '$_page exports services/c.dart',
    ]);
  });

  test('a view imports no file of models/ that uses Riverpod', () {
    for (final riverpod in [
      'package:riverpod/riverpod.dart',
      'package:flutter_riverpod/flutter_riverpod.dart',
    ]) {
      expect(
        _offences({
          _page: _importing([
            'models/activity/feed.dart',
            'models/activity/item.dart',
          ]),
          'models/activity/feed.dart':
              "import '$riverpod'; import 'item.dart';",
          'models/activity/item.dart': "import 'dart:ui';",
        }).where((offence) => offence.startsWith(_page)),
        ['$_page imports models/activity/feed.dart'],
      );
    }
  });

  test('a view reaches it through neither a helper nor its view model', () {
    const navigation = {
      'models/app/navigation.dart': "import 'package:riverpod/riverpod.dart';",
    };
    const helper = 'features/album/open_album.dart';

    expect(
      _offences({
        ...navigation,
        helper: _importing(['models/app/navigation.dart']),
      }),
      ['$helper imports models/app/navigation.dart'],
    );
    expect(
      _offences({
        ...navigation,
        _viewModel:
            "import 'package:frontend/models/app/navigation.dart';"
            "export 'package:frontend/models/app/navigation.dart';"
            '${_viewModelOf('Album')}',
      }),
      ['$_viewModel exports models/app/navigation.dart'],
    );
  });

  test('a view imports view models, plain models, the design layer, shared '
      'widgets, public files and packages', () {
    expect(
      _offences({
        ..._search,
        _viewModel: _viewModelOf('Album'),
        _page: '''
import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/common/row.dart';
import '../viewmodel/album_view_model.dart';
import '../../search/search.dart';
import '../../search/search_viewmodel.dart';
import 'parts/row.dart';
''',
      }),
      isEmpty,
    );
  });
}

void _viewModelTests() {
  final declaration = _viewModelOf('Album');

  test('a view model imports no widgets, no ui/ and no view', () {
    expect(
      _offences({
        ..._search,
        _viewModel:
            '''
import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:audio_service/audio_service.dart';
import 'package:url_launcher/link.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/main.dart';
import 'package:frontend/features/search/search.dart';
$declaration
''',
      }),
      [
        '$_viewModel imports package:flutter/material.dart',
        '$_viewModel imports package:flutter/widgets.dart',
        '$_viewModel imports package:flutter_riverpod/flutter_riverpod.dart',
        '$_viewModel imports ui/design/box.dart',
        '$_viewModel imports ui/session_controller.dart',
        '$_viewModel imports main.dart',
        '$_viewModel imports features/search/search.dart',
        '$_viewModel imports package:audio_service/audio_service.dart',
        '$_viewModel imports package:url_launcher/link.dart',
      ],
    );
  });

  test('a file with both a widget and a view model is caught', () {
    expect(
      _offences({
        _page:
            '''
import 'package:flutter/widgets.dart';
class AlbumPage extends StatelessWidget {}
$declaration
''',
      }),
      ['$_page imports package:flutter/widgets.dart'],
    );
  });

  test('a view that a view model imports is caught as its helper', () {
    expect(
      _offences({
        _viewModel: "import '../view/album_page.dart'; $declaration",
        _page: "import 'package:flutter/widgets.dart';",
      }),
      ['$_page imports package:flutter/widgets.dart'],
    );
  });

  test('a view model imports the model and other view models', () {
    expect(
      _offences({
        ..._search,
        _viewModel:
            '''
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:riverpod/riverpod.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/providers/a.dart';
import 'package:frontend/repositories/b.dart';
import 'package:frontend/services/c.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/playback/queue_player.dart';
import '../../search/search_viewmodel.dart';
$declaration
''',
      }),
      isEmpty,
    );
  });

  test('a view model exports only view models and plain models', () {
    expect(
      _offences({
        _viewModel:
            '''
export 'album_state.dart';
export 'package:frontend/models/app/toast.dart';
export 'package:frontend/providers/a.dart';
export 'package:frontend/repositories/b.dart';
$_ioExports
$declaration
''',
        'features/album/viewmodel/album_state.dart': '',
      }),
      [
        '$_viewModel exports providers/a.dart',
        '$_viewModel exports repositories/b.dart',
        for (final uri in _ioPackages) '$_viewModel exports $uri',
      ],
    );
  });
}

void _viewModelFilesTests() {
  Set<String> found(Map<String, String> sources) =>
      viewModelFiles(SourceTree(sources, package: 'frontend'));

  test('a view model is found by its class, wherever the file is', () {
    expect(
      found({
        'features/album/view/anything.dart':
            "import 'package:frontend/services/c.dart';"
            'class Anything extends ViewModel<int> {}',
        'features/artist/base.dart':
            "import 'package:frontend/services/c.dart';"
            'abstract class ListViewModel<S> extends ViewModel<S> {}',
        'features/artist/list.dart':
            "import 'base.dart'; import 'package:frontend/services/c.dart';"
            'class ArtistList extends ListViewModel<int> {}',
        'features/artist/viewmodel/artist_view_model.dart':
            "import 'package:frontend/services/c.dart';"
            'class ArtistViewModel {}',
      }),
      {
        'features/album/view/anything.dart',
        'features/artist/base.dart',
        'features/artist/list.dart',
      },
    );
  });

  test('the files of its feature that a view model imports count with it', () {
    const helper = "import 'package:frontend/services/c.dart';";

    expect(
      found({
        _viewModel:
            "import 'paging.dart';"
            "import 'package:frontend/features/other/helper.dart';"
            'class AlbumViewModel extends ViewModel<int> {}',
        'features/album/viewmodel/paging.dart': "import 'cursor.dart'; $helper",
        'features/album/viewmodel/cursor.dart': helper,
        'features/album/viewmodel/unused.dart': helper,
        'features/other/helper.dart': helper,
      }),
      {
        _viewModel,
        'features/album/viewmodel/paging.dart',
        'features/album/viewmodel/cursor.dart',
      },
    );
  });

  test('a file that reaches only view models and plain types counts too', () {
    expect(
      found({
        ..._search,
        'features/album/album_viewmodel.dart':
            "export 'types.dart';"
            "export 'package:frontend/features/search/search_viewmodel.dart';",
        'features/album/types.dart':
            "import 'package:frontend/models/track.dart';",
      }),
      {
        'features/album/album_viewmodel.dart',
        'features/album/types.dart',
        'features/search/search_viewmodel.dart',
        'features/search/viewmodel/search_view_model.dart',
      },
    );
  });
}

void _viewModelShapeTests() {
  test('a view model needs its three parts, wherever the file is', () {
    for (final file in [_viewModel, _page, 'ui/shell/a.dart', 'new/b.dart']) {
      expect(
        _offences({file: 'class AlbumViewModel extends ViewModel<int> {}'}),
        [
          '$file declares AlbumViewModel without a commands interface',
          '$file declares AlbumViewModel without a state provider',
        ],
      );
      expect(_offences({file: _viewModelOf('Album')}), isEmpty);
    }
  });
}

void _viewModelElsewhereTests() {
  test('a view model outside features/ holds no widget, nor do the files of '
      'its folder that it imports', () {
    const viewModel = 'ui/shell/dock_view_model.dart';
    const state = 'ui/shell/dock_state.dart';
    const widgets = "import 'package:flutter/widgets.dart';";

    expect(
      _offences({
        viewModel: "$widgets ${_viewModelOf('Dock', state: 'Widget')}",
        'ui/shell/dock.dart': widgets,
      }),
      ['$viewModel imports package:flutter/widgets.dart'],
    );
    expect(_offences({viewModel: "$_ioExports ${_viewModelOf('Dock')}"}), [
      for (final uri in _ioPackages) '$viewModel exports $uri',
    ]);
    expect(
      _offences({
        viewModel:
            "import 'dock_state.dart'; import '../looks.dart';"
            "import 'package:frontend/services/c.dart';"
            "import 'package:riverpod/riverpod.dart';"
            "${_viewModelOf('Dock', state: 'DockState')}",
        state: '$widgets class DockState { final Widget child; }',
        'ui/looks.dart': "export 'package:flutter/widgets.dart';",
      }),
      [
        '$viewModel imports ui/looks.dart',
        '$state imports package:flutter/widgets.dart',
      ],
    );
  });
}

void _stateTypesTests() {
  /// What the rules say of a state with a field of a type of [file].
  List<String> holding(String file, {String imports = ''}) => _offences({
    _viewModel:
        "import 'album_state.dart';"
        "${_viewModelOf('Album', state: 'AlbumState')}",
    'features/album/viewmodel/album_state.dart':
        "import 'package:frontend/$file';"
        'class AlbumState { final List<AlbumRow> rows; }'
        'class AlbumRow { final Held held; }',
    file: '$imports class Held {}',
  });

  test('a state holds no type of the model or of another feature', () {
    for (final (file, imports) in [
      ('repositories/a.dart', ''),
      ('services/b.dart', ''),
      ('providers/c.dart', ''),
      ('database/d.dart', ''),
      ('playback/e.dart', ''),
      ('features/search/search_viewmodel.dart', ''),
      (
        'models/app/navigation.dart',
        "import 'package:riverpod/riverpod.dart';",
      ),
    ]) {
      expect(holding(file, imports: imports), [
        'features/album/viewmodel/album_state.dart keeps Held of $file in '
            'AlbumRow',
      ]);
    }
  });

  test('a state holds types of its feature and of plain models', () {
    expect(holding('models/ui/track_ui.dart'), isEmpty);
    expect(holding('features/album/held.dart'), isEmpty);
    expect(holding('services/b.dart'), hasLength(1));
  });

  test('a plain model in a state holds no type of the model either', () {
    const recap = 'models/annual_recap.dart';

    expect(
      _offences({
        _viewModel:
            "import 'package:frontend/$recap';"
            "${_viewModelOf('Album', state: 'AnnualRecap')}",
        recap:
            "import '../repositories/history_snapshot.dart';"
            'class AnnualRecap { final HistorySnapshotToken token; }',
        'repositories/history_snapshot.dart': 'class HistorySnapshotToken {}',
      }),
      [
        '$recap keeps HistorySnapshotToken of '
            'repositories/history_snapshot.dart in AnnualRecap',
      ],
    );
  });
}

void _fileLengthTests() {
  String ofLength(int lines, String source) =>
      source + '\n' * (lines - '\n'.allMatches(source).length);

  test('a view model and its helper have 400 lines, whatever their folder', () {
    const viewModel = 'features/album/view/album.dart';
    const helper = 'features/album/paging.dart';
    List<String> offences(int lines) => _offences({
      viewModel: ofLength(
        lines,
        "import '../paging.dart';${_viewModelOf('Album')}",
      ),
      helper: ofLength(lines, "import 'package:frontend/services/c.dart';"),
    });

    expect(offences(400), isEmpty);
    expect(offences(401), [
      '$viewModel has 401 lines, over 400',
      '$helper has 401 lines, over 400',
    ]);
  });

  test('every other file of features/ has 300 lines, whatever its folder', () {
    const inViewModelFolder = 'features/album/viewmodel/header.dart';
    List<String> offences(int lines) {
      final view = ofLength(lines, "import 'package:flutter/widgets.dart';");
      return _offences({
        _page: view,
        inViewModelFolder: view,
        'ui/shell/app.dart': view,
      });
    }

    expect(offences(300), isEmpty);
    expect(offences(301), [
      '$_page has 301 lines, over 300',
      '$inViewModelFolder has 301 lines, over 300',
    ]);
  });
}

void _baseClassTests() {
  test('a feature class on another state holder is caught', () {
    for (final (declaration, base) in [
      ('class X extends Notifier<int> {}', 'Notifier'),
      ('class X extends AsyncNotifier<int> {}', 'AsyncNotifier'),
      ('class X extends StreamNotifier<int> {}', 'StreamNotifier'),
      ('class X extends StateNotifier<int> {}', 'StateNotifier'),
      ('class X extends ChangeNotifier {}', 'ChangeNotifier'),
      ('class X extends ValueNotifier<int> {}', 'ValueNotifier'),
      ('class X with ChangeNotifier {}', 'ChangeNotifier'),
      ('class X = Object with ChangeNotifier;', 'ChangeNotifier'),
    ]) {
      expect(_offences({_viewModel: declaration}), [
        '$_viewModel declares X, a $base that is no ViewModel',
      ]);
    }
  });

  test('logic without the base class cannot reach the model', () {
    expect(
      _offences({
        _viewModel:
            "import 'package:frontend/repositories/b.dart';"
            'class AlbumLogic {}',
      }),
      ['$_viewModel imports repositories/b.dart'],
    );
  });
}

void _featureBoundaryTests() {
  const private = [
    'features/search/view/search_page.dart',
    'features/search/viewmodel/search_view_model.dart',
  ];

  test("another feature's subfolders are private", () {
    expect(_offences({..._search, _page: _importing(private)}), [
      for (final target in private) '$_page reaches into $target',
    ]);
    expect(_offences({..._search, 'ui/shell/app.dart': _importing(private)}), [
      for (final target in private) 'ui/shell/app.dart reaches into $target',
    ]);
  });

  test('its own subfolders and the public files of others are not', () {
    expect(
      _offences({
        ..._search,
        _routes: "export 'view/album_page.dart';",
        _page: _importing([
          'features/album/view/parts/row.dart',
          'features/search/search.dart',
          'features/search/search_viewmodel.dart',
        ]),
        'ui/shell/app.dart': _importing([_routes, _publicViewModel]),
      }),
      isEmpty,
    );
  });

  test('Settings imports no other feature, which may import it', () {
    const settings = 'features/settings/settings_viewmodel.dart';
    const others = [
      'features/search/search.dart',
      'features/search/search_viewmodel.dart',
    ];

    expect(
      _offences({
        ..._search,
        'features/settings/view/settings_page.dart': _importing([
          settings,
          ...others,
        ]),
        settings:
            "export 'package:frontend/features/search/search_viewmodel.dart';",
        _publicViewModel: _importing([settings]),
      }),
      unorderedEquals([
        for (final target in others)
          'features/settings/view/settings_page.dart imports $target',
        '$settings exports features/search/search_viewmodel.dart',
      ]),
    );
    expect(appSources.files.keys.where(settingsFeature.holds), isNotEmpty);
  });
}

void _designLayerTests() {
  test('the design layer imports only itself and packages without a look', () {
    const rain = 'ui/design/effects/rain.dart';
    const forbidden = [
      'models/ui/track_ui.dart',
      'providers/a.dart',
      'ui/common/row.dart',
      'ui/shell/shell_chrome.dart',
      'ui/widgets/track_tile.dart',
      'features/album/album.dart',
    ];

    expect(_offences({rain: _importing(forbidden)}), [
      for (final target in forbidden) '$rain imports $target',
    ]);
    expect(
      _offences({
        rain:
            "import 'package:flutter/widgets.dart';"
            "import '../tokens.dart';",
      }),
      isEmpty,
    );
    for (final look in ['material', 'cupertino']) {
      expect(_offences({rain: "import 'package:flutter/$look.dart';"}), [
        '$rain imports package:flutter/$look.dart',
      ]);
    }
    _expectNoIoPackages(rain);
  });

  test('the design layer names each type size in its tokens', () {
    const file = 'ui/design/strip.dart';
    const tokens = 'ui/design/tokens.dart';

    for (final (source, sizes) in [
      ('final a = style.copyWith(fontSize: 15.03);', ['15.03']),
      ('final a = Lettering(fontSize: b ? 13.3 : 12);', ['13.3', '12']),
    ]) {
      expect(_offences({file: source}), [
        for (final size in sizes) '$file passes $size as fontSize',
      ]);
      expect(_offences({tokens: source}), isEmpty);
    }
    expect(
      _offences({
        file: 'final a = style.copyWith(fontSize: osml.typeSize(.tab));',
      }),
      isEmpty,
    );
  });

  test('the design layer offers no number', () {
    const file = 'ui/design/gaps.dart';

    for (final (source, offer) in [
      ('const gap = 8;', 'int gap'),
      ('const gap = 8.5;', 'double gap'),
      ('final num gap = _gap;', 'num gap'),
      ('class Gaps { static const small = 8; }', 'int Gaps.small'),
      ('enum Gap { small; double get size => 8; }', 'double Gap.size'),
    ]) {
      expect(_offences({file: source}), ['$file offers the $offer']);
      expect(_offences({'ui/common/gaps.dart': source}), isEmpty);
    }
    expect(_offences({file: 'const _gap = 8;'}), isEmpty);
  });
}

void _readyMadeLookTests() {
  test('no view or shared widget uses material or cupertino', () {
    for (final file in [
      _page,
      _routes,
      'features/album/view/parts/row.dart',
      _sharedRow,
    ]) {
      for (final look in ['material', 'cupertino']) {
        final uri = 'package:flutter/$look.dart';

        expect(_offences({file: "import '$uri';"}), ['$file imports $uri']);
        expect(_offences({file: "export '$uri';"}), ['$file exports $uri']);
      }
    }
  });

  test('the model hands no screen material or cupertino', () {
    for (final file in [
      'models/track.dart',
      'services/a.dart',
      'providers/a.dart',
    ]) {
      for (final look in ['material', 'cupertino']) {
        final uri = 'package:flutter/$look.dart';

        expect(_offences({file: "export '$uri';"}), ['$file exports $uri']);
      }
    }
  });
}

void _viewNameTests() {
  const widgets = "import 'package:flutter/widgets.dart';";

  test('a view makes no gesture, route, dialog or text style of its own', () {
    for (final (code, name) in [
      ('final a = GestureDetector(onTap: b);', 'GestureDetector'),
      ('void a(BuildContext b) => Navigator.of(b).pop();', 'Navigator'),
      ('final a = showGeneralDialog(context: b);', 'showGeneralDialog'),
      ('const a = TextStyle(inherit: false);', 'TextStyle'),
    ]) {
      for (final view in [_page, _routes, 'features/album/cover_button.dart']) {
        expect(_offences({view: '$widgets$code'}), ['$view uses $name']);
      }
      expect(_offences({'ui/design/button.dart': '$widgets$code'}), isEmpty);
      expect(_offences({_sharedRow: '$widgets$code'}), isEmpty);
    }
  });

  test('what only Material offers is told once, by its import', () {
    expect(
      _offences({
        _page: '''
import 'package:flutter/material.dart';
final a = InkWell(onTap: () => showDialog(context: b));
final c = GestureDetector(onTap: () => showModalBottomSheet(context: b));
final d = [showMenu, ScaffoldMessenger.of(b)];
''',
      }),
      unorderedEquals([
        '$_page imports package:flutter/material.dart',
        '$_page uses GestureDetector',
      ]),
    );
  });
}

void _viewNumberTests() {
  List<String> offences(String expression) => _offences({
    _page: "import 'package:flutter/widgets.dart'; final a = $expression;",
  });

  test('a view writes no number for a colour, an inset or a font size', () {
    for (final (expression, passes) in [
      ('Color(0xFF112233)', '0xFF112233 to Color'),
      ('const Color.fromRGBO(0, 0, 0, 0.5)', '0.5 to Color.fromRGBO'),
      ('EdgeInsets.all(8)', '8 to EdgeInsets.all'),
      ('const EdgeInsets.only(left: 8)', '8 to EdgeInsets.only'),
      ('EdgeInsets.symmetric(vertical: 8)', '8 to EdgeInsets.symmetric'),
      ('EdgeInsets.fromLTRB(0, 8, 0, 0)', '8 to EdgeInsets.fromLTRB'),
      ('EdgeInsetsGeometry.all(8)', '8 to EdgeInsetsGeometry.all'),
      (
        'EdgeInsetsDirectional.only(start: 8)',
        '8 to EdgeInsetsDirectional.only',
      ),
      ('style.copyWith(fontSize: 14)', '14 as fontSize'),
    ]) {
      expect(offences(expression), ['$_page passes $passes']);
    }
    for (final allowed in [
      'EdgeInsets.all(osml.space(.md))',
      'EdgeInsets.zero',
      'EdgeInsets.only(left: 0, top: 0.0)',
      'const Color(0x00000000)',
      'style.copyWith(fontSize: osml.size(.md))',
      'Text(b, maxLines: 2)',
    ]) {
      expect(offences(allowed), isEmpty, reason: allowed);
    }
  });

  test('a feature file without widgets holds no look for a view either', () {
    const looks = 'features/album/looks.dart';

    expect(
      _offences({
        looks: '''
import 'package:flutter/painting.dart';
const a = EdgeInsets.all(8);
const b = Color(0xFF112233);
const c = TextStyle(fontSize: 14);
''',
      }),
      [
        '$looks uses TextStyle',
        '$looks passes 8 to EdgeInsets.all',
        '$looks passes 0xFF112233 to Color',
        '$looks passes 14 as fontSize',
      ],
    );
  });

  test('a view writes no number in a shorthand for a colour or an inset', () {
    for (final (call, number) in [
      ('const .new(0xFF112233)', '0xFF112233 to .new'),
      ('.from(alpha: 0.5, red: 0, green: 0, blue: 0)', '0.5 to .from'),
      ('.all(8)', '8 to .all'),
      ('const .only(left: 8)', '8 to .only'),
      ('.symmetric(vertical: 8)', '8 to .symmetric'),
      ('const .fromLTRB(0, 8, 0, 0)', '8 to .fromLTRB'),
      ('const .directional(start: 8)', '8 to .directional'),
      ('.fromSTEB(0, 8, 0, 0)', '8 to .fromSTEB'),
      ('.fromARGB(255, 0, 0, 0)', '255 to .fromARGB'),
      ('const .fromRGBO(0, 0, 0, 0.5)', '0.5 to .fromRGBO'),
    ]) {
      expect(offences('Panel(b: $call)'), ['$_page passes $number']);
    }
  });
}

void _featureCodeTests() {
  final viewModel = _viewModelOf('Album');

  test('no feature file, view model or view, names the path of a file', () {
    const code = 'final a = [track.filePath, track.damagedFilePath];';

    for (final (file, source) in [
      (_page, "import 'package:flutter/widgets.dart'; $code"),
      (_viewModel, '$viewModel $code'),
    ]) {
      expect(_offences({file: source}), [
        '$file uses track.filePath',
        '$file uses track.damagedFilePath',
      ]);
    }
    expect(_offences({'services/a.dart': code}), isEmpty);
  });

  test('of the values only ValueEqual declares its ==, and beside it the two '
      'pictures, which extend a class of Flutter', () {
    const code = 'class Money { bool operator ==(Object other) => true; }';
    const valueEqual = 'models/app/value_equal.dart';
    const picture = 'providers/cover_art_cache_manager.dart';

    for (final (file, source) in [
      (_page, "import 'package:flutter/widgets.dart'; $code"),
      (_viewModel, '$viewModel $code'),
      ('models/app/toast.dart', code),
      ('models/track.dart', code),
      ('models/activity/item.dart', code),
      ('services/a.dart', code),
      (picture, '${code.replaceFirst('Money', 'CoverArtImageProvider')} $code'),
      (valueEqual, '${code.replaceFirst('Money', 'ValueEqual')} $code'),
    ]) {
      expect(_offences({file: source}), ['$file uses Money.operator ==']);
    }
  });

  test('a value class that leaves a field out of its list is told', () {
    expect(
      _offences({
        'models/app/value_equal.dart': 'abstract class ValueEqual {}',
        'services/price.dart': '''
import '../models/app/value_equal.dart';
class Price extends ValueEqual {
  final int cents;
  final String currency;
  List<Object?> get fields => [cents];
}
''',
      }),
      ['services/price.dart leaves currency out of the fields of Price'],
    );
  });
}

void _platformTests() {
  test('only the capabilities service reads the platform', () {
    expect(
      _offences({
        'services/capabilities.dart':
            'final a = [kIsWeb, defaultTargetPlatform, TargetPlatform.iOS];',
        'main.dart': 'final a = defaultTargetPlatform;',
        'services/a.dart': 'final a = kIsWeb;',
        'services/b.dart': '// kIsWeb in a comment',
        'services/c.dart': 'final a = Platform.isMacOS;',
        'services/d.dart': 'const a = Capabilities(platform: b);',
        'services/e.dart': 'final a = b == TargetPlatform.macOS;',
        'ui/f.dart': 'final a = Theme.of(context).platform;',
        'ui/g.dart': 'final a = theme.platform;',
        'ui/h.dart': 'final a = SystemChannels.platform.invokeMethod(b);',
        'scenarios/i.dart': 'const a = kIsWasm;',
        'ui/j.dart': 'final a = binding.accessibilityFeatures;',
        'ui/k.dart': 'final a = [view.locale, view.locales, c.localeName];',
      }),
      [
        'main.dart uses defaultTargetPlatform',
        'services/a.dart uses kIsWeb',
        'services/c.dart uses Platform',
        'services/e.dart uses TargetPlatform',
        'ui/f.dart uses .platform',
        'ui/g.dart uses theme.platform',
        'scenarios/i.dart uses kIsWasm',
        'ui/j.dart uses binding.accessibilityFeatures',
        'ui/k.dart uses view.locale',
        'ui/k.dart uses view.locales',
      ],
    );
  });
}

void _apiClientTests() {
  test('no file uses an API client of the whole process', () {
    expect(
      _offences({
        'services/a.dart': 'final a = [ApiClient.instance, ApiClient.init(b)];',
        'services/b.dart': '// ApiClient.instance\nfinal a = ApiClient(b);',
      }),
      [
        'services/a.dart uses ApiClient.instance',
        'services/a.dart uses ApiClient.init',
      ],
    );
  });
}

void _sharedWidgetTests() {
  test('a shared widget imports no feature, shell or old page, but the model '
      'and the design layer', () {
    const forbidden = [
      _routes,
      _publicViewModel,
      'ui/shell/shell_chrome.dart',
      'ui/widgets/track_tile.dart',
      'ui/session_controller.dart',
      'main.dart',
    ];

    expect(_offences({_sharedRow: _importing(forbidden)}), [
      for (final target in forbidden) '$_sharedRow imports $target',
    ]);
    _expectNoIoPackages(_sharedRow);
    expect(
      _offences({
        _sharedRow: '''
import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/providers/a.dart';
import 'package:frontend/services/b.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'parts/cover.dart';
''',
        'models/app/navigation.dart':
            "import 'package:riverpod/riverpod.dart';",
      }),
      isEmpty,
    );
  });

  test('a shared widget hands no view the model', () {
    expect(
      _offences({
        _sharedRow: '''
export 'package:frontend/services/a.dart';
export 'package:frontend/models/app/navigation.dart';
export 'package:frontend/models/track.dart';
export 'package:frontend/ui/design/tokens.dart';
export 'parts/cover.dart';
''',
        'models/app/navigation.dart':
            "import 'package:riverpod/riverpod.dart';",
      }),
      [
        '$_sharedRow exports services/a.dart',
        '$_sharedRow exports models/app/navigation.dart',
      ],
    );
  });
}

void _lowerLayerTests() {
  test('the model imports neither ui/ nor features/', () {
    const forbidden = [
      'ui/login_page.dart',
      'features/album/album.dart',
      'main.dart',
    ];

    for (final file in ['services/a.dart', 'models/ui/b.dart', 'new/c.dart']) {
      expect(_offences({file: _importing(forbidden)}), [
        for (final target in forbidden) '$file imports $target',
      ]);
    }
    expect(_offences({'main.dart': _importing(forbidden)}), isEmpty);

    const widgets = [
      'package:flutter/cupertino.dart',
      'package:flutter/material.dart',
      'package:flutter/rendering.dart',
      'package:flutter/widgets.dart',
    ];
    expect(
      _offences({
        'services/a.dart': [
          "import 'package:flutter/services.dart';",
          for (final uri in widgets) "import '$uri';",
        ].join(),
      }),
      [for (final uri in widgets) 'services/a.dart imports $uri'],
    );
  });

  test('models/app/ imports only models/ and packages without widgets', () {
    const toast = 'models/app/toast.dart';
    const forbidden = [
      'providers/a.dart',
      'services/b.dart',
      'database/c.dart',
    ];

    expect(_offences({toast: _importing(forbidden)}), [
      for (final target in forbidden) '$toast imports $target',
    ]);
    expect(
      _offences({
        toast:
            "import 'package:flutter/widgets.dart';"
            "import 'package:flutter_riverpod/flutter_riverpod.dart';",
      }).toSet(),
      {
        '$toast imports package:flutter/widgets.dart',
        '$toast imports package:flutter_riverpod/flutter_riverpod.dart',
      },
    );
    expect(
      _offences({
        toast:
            "import 'dart:ui';"
            "import 'package:riverpod/riverpod.dart';"
            "import '../library_scope.dart';",
      }),
      isEmpty,
    );
  });

  test('models/ exports only its plain files and packages', () {
    const track = 'models/track.dart';

    expect(
      _offences({
        track:
            "$_ioExports export 'package:frontend/services/a.dart';"
            "export 'app/navigation.dart';"
            "export 'track_names.dart';"
            "export 'dart:ui';",
        'models/app/navigation.dart':
            "import 'package:riverpod/riverpod.dart';",
        'models/track_names.dart': '',
      }),
      [
        for (final uri in _ioPackages) '$track exports $uri',
        '$track exports services/a.dart',
        '$track exports models/app/navigation.dart',
      ],
    );
    expect(
      _offences({
        track: _importing(['services/a.dart']),
      }),
      isEmpty,
    );
  });
}

void _playbackTests() {
  test('playback does not import the library queries, others do', () {
    final imports = _importing([libraryQueries]);

    expect(_offences({'playback/a.dart': imports}), [
      'playback/a.dart imports $libraryQueries',
    ]);
    expect(_offences({'services/a.dart': imports}), isEmpty);
  });

  test('playback names no library query, others do', () {
    const code = '''
BrowseRepository? a;
final b = ref.read(browseRepositoryProvider);
final c = [b.getTracksForScope(d), b.getTracksByUuids(d), b.getTracks()];
final e = [b.watchTracks(), b.watchAlbums(), b.watchArtists()];
''';

    const repository =
        'class BrowseRepository {'
        ' getTracksForScope() {} getTracksByUuids() {}'
        ' watchTracks() {} watchAlbums() {} watchArtists() {} }';

    expect(_offences({'playback/a.dart': code, libraryQueries: repository}), [
      'playback/a.dart uses BrowseRepository',
      'playback/a.dart uses browseRepositoryProvider',
      'playback/a.dart uses b.getTracksForScope',
      'playback/a.dart uses b.getTracksByUuids',
      'playback/a.dart uses b.getTracks',
      'playback/a.dart uses b.watchTracks',
      'playback/a.dart uses b.watchAlbums',
      'playback/a.dart uses b.watchArtists',
    ]);
    expect(_offences({'services/a.dart': code}), isEmpty);
  });

  test('playback names no query that the repository gains, but asks the '
      'server for a track', () {
    const repository = '''
class BrowseRepository {
  Stream<int> watchCount() => _count();
  Future<List<int>> newestOfYear(int year);
  Stream<int> _count() => empty;
  Future<int?> getTrack(int id);
}
class Other { void pause() {} }
''';

    expect(
      _offences({
        libraryQueries: repository,
        'playback/a.dart':
            'final a = [b.watchCount(), b?.newestOfYear(1), b.pause()];'
            'final c = [_count(), api.getTrack(1), b.getTrack(1)];',
      }),
      [
        'playback/a.dart uses b.watchCount',
        'playback/a.dart uses b.newestOfYear',
        'playback/a.dart uses b.getTrack',
      ],
    );
  });

  test('playback reads the database only to classify a failure', () {
    const code = 'final a = ref.read(databaseProvider);';

    expect(_offences({'playback/a.dart': code}), [
      'playback/a.dart uses databaseProvider',
    ]);
    for (final file in [
      'playback/source_failure_classifier.dart',
      'services/a.dart',
    ]) {
      expect(_offences({file: code}), isEmpty, reason: file);
    }
  });

  test('only PlaybackRequests records a click and starts playback', () {
    const code = '''
final a = ref.read(clickRecorderProvider);
final b = ClickRecorder();
final c = [d.admitReplacement(), d.activatePreparedSession()];
''';
    const provider = 'uses clickRecorderProvider';
    const recorder = 'uses ClickRecorder';
    const starts = [
      'uses d.admitReplacement',
      'uses d.activatePreparedSession',
    ];

    for (final (file, offences) in [
      ('playback/a.dart', [provider, recorder, ...starts]),
      ('services/history/a.dart', [provider, recorder, ...starts]),
      ('ui/album.dart', [provider, recorder, ...starts]),
      ('playback/playback_requests.dart', [recorder]),
      ('playback/queue_player.dart', [provider, recorder]),
      ('services/history/click_recorder.dart', starts),
    ]) {
      expect(_offences({file: code}), [
        for (final offence in offences) '$file $offence',
      ]);
    }
  });
}

void _scenarioTests() {
  test('only the scenario code imports the scenario code', () {
    const scenarioCode = ['scenarios/runner.dart', 'scenario_main.dart'];

    for (final file in ['main.dart', 'ui/login_page.dart', 'services/a.dart']) {
      expect(
        _offences({file: _importing(scenarioCode)}),
        containsAll([
          for (final target in scenarioCode) '$file imports $target',
        ]),
      );
    }
    expect(
      _offences({
        'scenario_main.dart': _importing(['scenarios/runner.dart']),
        'scenarios/runner.dart': _importing(['ui/login_page.dart']),
      }),
      isEmpty,
    );
  });

  test('the scenario code imports neither the network nor storage', () {
    const fake = 'scenarios/fakes/album_fakes.dart';
    const forbidden = [
      ..._ioPackages,
      'package:frontend/database/database.dart',
    ];

    expect(
      _offences({
        fake: [for (final uri in forbidden) "import '$uri';"].join(),
      }),
      [
        for (final uri in forbidden)
          '$fake imports ${uri.replaceFirst('package:frontend/', '')}',
      ],
    );
  });

  test('the scenario code declares no view model or other state holder', () {
    const fake = 'scenarios/fakes/album_fakes.dart';

    expect(
      _offences({
        _viewModel: _viewModelOf('Album'),
        fake:
            'abstract class A extends AlbumViewModel {}'
            'class B extends Object with ChangeNotifier {}'
            'class C implements AlbumApi {}',
      }),
      ['$fake declares A, a ViewModel', '$fake declares B, a ChangeNotifier'],
    );
  });
}

void _scenarioCodeTests() {
  test('the scenario code opens no connection or database and reads no '
      'clock', () {
    const code = '''
final a = ApiClient(b);
final c = HttpClient();
AppDatabase? d;
final e = DateTime.now();
final f = DateTime.timestamp;
const g = SystemClock();
final h = Stopwatch()..start();
final i = DateTime.utc(2026);
final j = Listen(at: .now());
''';

    for (final file in ['scenario_main.dart', 'scenarios/fakes/albums.dart']) {
      expect(_offences({file: code}), [
        '$file uses ApiClient',
        '$file uses HttpClient',
        '$file uses AppDatabase',
        '$file uses DateTime.now',
        '$file uses DateTime.timestamp',
        '$file uses SystemClock',
        '$file uses Stopwatch',
        '$file uses .now',
      ]);
    }
    expect(_offences({'services/a.dart': code}), isEmpty);
  });
}

void _soleImporterTests() {
  const kept = [
    'package:just_audio/just_audio.dart',
    'package:audio_session/audio_session.dart',
    'package:audio_service/audio_service.dart',
    'package:url_launcher/url_launcher.dart',
    'services/external_browser.dart',
    'services/external_links.dart',
    'package:flutter_riverpod/legacy.dart',
  ];
  final imports = [
    for (final target in kept)
      "import '${target.contains(':') ? '' : 'package:frontend/'}$target';",
  ].join();

  test('plugins, the browser and old providers keep to their importers', () {
    for (final file in [
      'playback/queue_player.dart',
      'services/lastfm/lastfm_service.dart',
      'ui/integrations/integrations_controller.dart',
    ]) {
      for (final word in ['import', 'export']) {
        expect(_offences({file: imports.replaceAll('import', word)}), [
          for (final target in kept) '$file ${word}s $target',
        ]);
      }
    }
  });

  test('the model imports riverpod, not the Riverpod of widgets', () {
    const widgets = 'package:flutter_riverpod/flutter_riverpod.dart';
    const misc = 'package:flutter_riverpod/misc.dart';
    expect(
      _offences({
        'services/a.dart':
            "import '$widgets'; import '$misc';"
            "import 'package:riverpod/riverpod.dart';",
      }),
      ['services/a.dart imports $widgets', 'services/a.dart imports $misc'],
    );
  });

  test('one file of the model still reads the Riverpod of widgets', () {
    expect(
      [
        for (final file in appSources.files.values)
          if (!file.path.startsWith(RegExp('ui/|features/|scenarios/')) &&
              file.path.contains('/') &&
              file.imports.any(
                (i) => i.startsWith('package:flutter_riverpod/'),
              ))
            file.path,
      ],
      ['services/download_providers.dart'],
    );
  });

  test('an importer may import its own and none of the others', () {
    for (final (:importers, target: _, because: _) in soleImporters) {
      for (final importer in importers) {
        expect(_offences({importer: imports}), hasLength(kept.length - 1));
      }
    }
  });

  test('each of those files imports what is kept to it', () {
    for (final (:importers, :target, because: _) in soleImporters) {
      for (final importer in importers) {
        expect(
          appSources.files[importer]?.imports,
          contains(startsWith(target)),
          reason: importer,
        );
      }
    }
  });
}

void _shellTests() {
  test('only main.dart, the scenario code and the shell import the shell, but '
      'for the insets of the old pages', () {
    const frame = 'ui/shell/app_frame.dart';
    const insets = 'ui/shell/shell_chrome.dart';

    for (final file in ['ui/startup_gate.dart', 'ui/session/a_host.dart']) {
      expect(
        _offences({
          file: _importing([frame, insets]),
        }),
        ['$file imports $frame'],
      );
      expect(_offences({file: "export 'package:frontend/$frame';"}), [
        '$file exports $frame',
      ]);
    }
    for (final file in ['main.dart', 'scenarios/runner.dart', frame]) {
      expect(
        _offences({
          file: _importing(['ui/shell/app_root.dart']),
        }),
        isEmpty,
      );
    }
  });
}

void _oldPageTests() {
  test('an old page imports no model command, its controller does', () {
    final imports = _importing(modelCommands);

    expect(_offences({'ui/album_page.dart': imports}), [
      for (final target in modelCommands) 'ui/album_page.dart imports $target',
    ]);
    for (final controller in [
      'class A extends ChangeNotifier {}',
      'class A extends Paging {} class Paging extends ChangeNotifier {}',
      'class A implements AlbumControls {}',
    ]) {
      expect(_offences({'ui/album.dart': '$imports$controller'}), isEmpty);
    }
  });

  test('the old session and uploads pages import no model internals', () {
    const forbidden = [
      'services/x.dart',
      'api/x.dart',
      'repositories/x.dart',
      'database/x.dart',
    ];

    for (final page in ['ui/login_page.dart', 'ui/uploads/uploads_page.dart']) {
      expect(_offences({page: _importing(forbidden)}), [
        for (final target in forbidden) '$page imports $target',
      ]);
    }
    expect(
      _offences({
        'ui/uploads/uploads_page.dart': _importing(uploadsPlainValues),
      }),
      isEmpty,
    );
  });

  test('the old uploads controllers do not import dart:io', () {
    for (final controller in oldUploadsControllers) {
      expect(
        _offences({
          controller: "import 'dart:io'; class A extends ChangeNotifier {}",
        }),
        ['$controller imports dart:io'],
      );
    }
  });
}

void _libTests() {
  test('lib/ follows every rule', () {
    expect([
      for (final rule in layeringRules(appSources))
        ...rule.offencesIn(appSources),
    ], isEmpty);
  });

  test('every file of lib/ was read', () {
    expect(appSources.files.keys.toSet(), {
      for (final entry in Directory('lib').listSync(recursive: true))
        if (entry is File &&
            entry.path.endsWith('.dart') &&
            !entry.path.endsWith('.g.dart'))
          entry.path.substring('lib/'.length),
    });
  });

  test('ViewModel is declared once, in models/app/', () {
    expect(
      [
        for (final file in appSources.files.values)
          for (final type in file.classes)
            if (type.name == 'ViewModel') file.path,
      ],
      ['models/app/view_model.dart'],
    );
  });

  test('every file the table names exists', () {
    expect(
      appSources.files.keys,
      containsAll({
        libraryQueries,
        ...modelCommands,
        ...oldSessionViews,
        ...oldUploadsControllers,
        ...uploadsPlainValues,
      }),
    );
  });

  test('every name of the app that the table bars is still in its code', () {
    final barred = {
      for (final rule in layeringRules(appSources).whereType<NamesRule>())
        ...rule.barred,
    };
    final inCode = {for (final file in appSources.files.values) ...file.names};
    const notDeclaredInLib = {
      'GestureDetector',
      'Navigator',
      'showGeneralDialog',
      'TextStyle',
      'defaultTargetPlatform',
      'TargetPlatform',
      'kIsWeb',
      'kIsWasm',
      'Platform',
      '.platform',
      'accessibilityFeatures',
      '.locale',
      '.locales',
      'operator ==',
      'HttpClient',
      '.now',
      '.timestamp',
      'Stopwatch',
      'ApiClient.instance',
      'ApiClient.init',
    };

    expect(barred, containsAll(notDeclaredInLib));
    expect(barred.difference(notDeclaredInLib).difference(inCode), isEmpty);
  });

  test('main.dart is in no layer because it starts the ui', () {
    expect(appSources.files['main.dart']!.imports, contains(startsWith('ui/')));
  });
}
