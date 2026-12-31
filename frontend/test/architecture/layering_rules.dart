// The app's layers, what each may import, what its code may hold and what shape
// a view model has. To add or change a rule, edit the table in [layeringRules];
// import_rules.dart says what each kind of rule checks, and
// layering_rules_test.dart holds lib/ to them.
import '../helpers/lib_sources.dart';
import 'import_rules.dart';
import 'source_tree.dart';

/// The app's own lib/.
final appSources = SourceTree(libSources(), package: 'frontend');

final _features = Layer.folder('features/');
final settingsFeature = Layer.folder('features/settings/');
final _models = Layer.folder('models/');
final _appModels = Layer.folder('models/app/');
final _playback = Layer.folder('playback/');
final _design = Layer.folder('ui/design/');
final _common = Layer.folder('ui/common/');
final _shell = Layer.folder('ui/shell/');

/// The pages from before `features/`, with their controllers.
final _oldPages = Layer(
  'the old pages',
  (target) =>
      target.startsWith('ui/') &&
      !_design.holds(target) &&
      !_common.holds(target) &&
      !_shell.holds(target),
);

/// The debug-only scripted runs: they open real pages over made-up data.
final scenarioCode = Layer(
  'the scenario code',
  (target) => target == 'scenario_main.dart' || target.startsWith('scenarios/'),
);

/// Everything below the screens. `main.dart` is in no layer: it starts the app,
/// so it may import any of them and none of them may import it.
final _model = Layer(
  'the model',
  (target) =>
      !_packages.holds(target) &&
      !scenarioCode.holds(target) &&
      !target.startsWith('ui/') &&
      !target.startsWith('features/') &&
      target != 'main.dart',
);

final _packages = Layer('packages', (target) => target.contains(':'));
final _ioFreePackages = Layer(
  'packages without files, network or database',
  (target) => _packages.holds(target) && !_io.holds(target),
);
final _viewPackages = Layer(
  'packages without a ready-made look, files, network or database',
  (target) =>
      _ioFreePackages.holds(target) &&
      !const {
        'package:flutter/cupertino.dart',
        'package:flutter/material.dart',
      }.contains(target),
);
final _headlessPackages = Layer(
  'packages without widgets',
  (target) =>
      _packages.holds(target) &&
      !const {
        'package:flutter/cupertino.dart',
        'package:flutter/material.dart',
        'package:flutter/rendering.dart',
        'package:flutter/widgets.dart',
      }.contains(target) &&
      !target.startsWith('package:flutter_riverpod/'),
);
final _handedPackages = Layer(
  'packages without widgets, files, network or database',
  (target) => _headlessPackages.holds(target) && _ioFreePackages.holds(target),
);
final _modelPackages = Layer(
  'packages without widgets, or the legacy Riverpod',
  (target) =>
      _headlessPackages.holds(target) ||
      target == 'package:flutter_riverpod/legacy.dart',
);

/// The files of `models/` that use no Riverpod package. The others declare
/// providers or hold state, such as the shared navigation.
Layer _plainModels(SourceTree lib) => Layer(
  'plain models',
  (target) =>
      _models.holds(target) &&
      !(lib.files[target]?.targets.any(_isRiverpod) ?? false),
);

bool _isRiverpod(String target) =>
    _packages.holds(target) && target.split('/').first.contains('riverpod');

/// The rules for [lib].
List<Rule> layeringRules(SourceTree lib) {
  return [
    ..._featureRules(lib),
    ..._sharedUiRules(lib),
    LayerRule(
      _model,
      mayImport: [_model, _modelPackages],
      because: 'the model knows no screens and no widgets, nor their Riverpod',
    ),
    ..._viewModelElsewhereRules(lib),
    ..._scenarioRules,
    NamesRule(
      Layer.anythingBut(
        Layer.files('the capabilities', ['services/capabilities.dart']),
      ),
      barred: const {
        'defaultTargetPlatform',
        'TargetPlatform',
        'kIsWeb',
        'kIsWasm',
        'Platform',
        '.platform',
        'accessibilityFeatures',
        '.locale',
        '.locales',
      },
      allowed: const {'SystemChannels.platform'},
      because: 'the app asks Capabilities what it can do here',
    ),
    NamesRule(
      Layer.anything(),
      barred: const {'ApiClient.instance', 'ApiClient.init'},
      because:
          'an API client belongs to one signed-in scope, never to the '
          'process',
    ),
    ..._valueRules,
    LayerRule(
      _appModels,
      mayImport: [_models, _headlessPackages],
      because: 'the types views and view models share hold no logic of either',
    ),
    LayerRule(
      _models,
      mayImport: [Layer.anything()],
      mayExport: [_plainModels(lib), _ioFreePackages],
      because: 'what a view may import of models/ hands it nothing else',
    ),
    ..._playbackRules(lib),
    for (final (:importers, :target, :because) in soleImporters)
      LayerRule(
        Layer.anythingBut(Layer.files('its importers', importers)),
        mayImport: [Layer.anythingBut(Layer.folder(target))],
        because: because,
      ),
    LayerRule(
      Layer(
        'all but the shell, main.dart and the scenario code',
        (target) =>
            !_shell.holds(target) &&
            !scenarioCode.holds(target) &&
            target != 'main.dart',
      ),
      mayImport: [
        Layer.anythingBut(_shell),
        Layer.files('the insets for old pages', ['ui/shell/shell_chrome.dart']),
      ],
      because: 'a page does not know the shell around it',
    ),
    ..._oldPageRules(lib),
  ];
}

/// What the rules find in a lib/ of [sources], as `<file> <what it does>`.
List<String> layeringOffences(Map<String, String> sources) {
  final lib = SourceTree(sources, package: 'frontend');
  return [
    for (final rule in layeringRules(lib))
      for (final offence in rule.offencesIn(lib))
        '${offence.file} ${offence.does}',
  ];
}

final List<Rule> _valueRules = [
  NamesRule(
    Layer.anything(),
    barred: const {'operator =='},
    allowed: const {
      'ValueEqual.operator ==',
      // A picture extends ImageProvider, so it cannot extend ValueEqual.
      'CoverArtImageProvider.operator ==',
      'PrintedCover.operator ==',
    },
    because: 'a value class extends ValueEqual and lists its fields',
  ),
  const ListedFieldsRule(
    'ValueEqual',
    because: 'two values that differ in a field are not equal',
  ),
];

/// The views and view models of `features/`. [lib] is needed first to find the
/// view models, which are known by their class and not by where they are.
List<Rule> _featureRules(SourceTree lib) {
  final viewModels = Layer.files('view models', viewModelFiles(lib));
  final views = Layer(
    'views',
    (target) => _features.holds(target) && !viewModels.holds(target),
  );
  final plainModels = _plainModels(lib);

  return [
    LayerRule(
      views,
      mayImport: [
        views,
        viewModels,
        plainModels,
        _design,
        _common,
        _viewPackages,
      ],
      because:
          'a view draws the state of a ViewModel, which reaches the model and '
          'the shared navigation, prompts and messages for it, in the look of '
          'the design layer',
    ),
    NamesRule(
      _features,
      barred: const {
        'GestureDetector',
        'Navigator',
        'showGeneralDialog',
        'TextStyle',
      },
      because:
          'a feature takes its controls, dialogs and text styles from the '
          'design layer and its ViewModel navigates',
    ),
    NumbersRule(
      _features,
      calls: _colorsAndInsets,
      arguments: const {'fontSize'},
      because: 'a feature takes its colours and sizes from the theme',
    ),
    NamesRule(
      _features,
      barred: const {'filePath', 'damagedFilePath'},
      because: 'where a file lies on disk is for the model to know',
    ),
    LayerRule(
      viewModels,
      mayImport: [viewModels, _model, _headlessPackages],
      mayExport: [viewModels, plainModels, _handedPackages],
      because:
          'a ViewModel, with what it imports of its feature, uses no widgets '
          'and hands no view the model, files, the network or a database',
    ),
    PrivateSubfoldersRule(
      'features/',
      because: 'a feature is used only through the files directly in it',
    ),
    LayerRule(
      settingsFeature,
      mayImport: [settingsFeature, Layer.anythingBut(_features)],
      because:
          'a feature hands its rows to the Settings page, which knows none of '
          'them',
    ),
    BaseClassRule(
      _features,
      use: 'ViewModel',
      barred: _stateHolders,
      because: 'state in a feature is held by a ViewModel',
    ),
    ..._shapeRules(viewModels, views, plainModels),
  ];
}

/// A view model that is not in `features/`.
List<Rule> _viewModelElsewhereRules(SourceTree lib) {
  final viewModels = Layer.files(
    'view models outside features/',
    _viewModelFilesOf(lib, Layer.anythingBut(_features)),
  );
  return [
    LayerRule(
      viewModels,
      mayImport: [viewModels, _model, _headlessPackages],
      mayExport: [viewModels, _model, _handedPackages],
      because:
          'a ViewModel uses no widgets and hands on no files, network or '
          'database, wherever it is',
    ),
  ];
}

/// What a view model is made of, and how long it and a view may be.
List<Rule> _shapeRules(Layer viewModels, Layer views, Layer plainModels) => [
  const StateHolderShapeRule(
    'ViewModel',
    because: 'a view reads a state provider and calls a commands provider',
  ),
  StateTypesRule(
    'ViewModel',
    mayHold: [plainModels],
    because: 'a state hands a view plain data, never a type of the model',
  ),
  FileLengthRule(
    viewModels,
    atMost: 400,
    because: 'a longer view model does the work of several',
  ),
  FileLengthRule(
    views,
    atMost: 300,
    because: 'a longer view is split into sections',
  ),
];

/// The classes, and their constructors as a shorthand: nothing is resolved, so
/// the `.all(2)` of a border is held to be that of an inset.
const _colorsAndInsets = {
  'Color',
  '.new',
  '.from',
  '.fromARGB',
  '.fromRGBO',
  'EdgeInsets',
  'EdgeInsetsDirectional',
  'EdgeInsetsGeometry',
  '.all',
  '.directional',
  '.fromLTRB',
  '.fromSTEB',
  '.only',
  '.symmetric',
};

/// The design layer and the widgets that features share.
List<Rule> _sharedUiRules(SourceTree lib) => [
  NumbersRule(
    Layer(
      'the design layer without its tokens',
      (target) => _design.holds(target) && target != 'ui/design/tokens.dart',
    ),
    arguments: const {'fontSize'},
    because: 'a type size that no step has is named once, in the tokens',
  ),
  LayerRule(
    _design,
    mayImport: [_design, _viewPackages],
    because:
        'the design layer knows nothing of the app, draws its own look and '
        'loads nothing',
  ),
  OfferedValuesRule(
    _design,
    barred: const {'num', 'int', 'double'},
    because: 'the app takes its sizes from the theme, as named steps',
  ),
  LayerRule(
    _common,
    mayImport: [_common, _design, _model, _viewPackages],
    mayExport: [_common, _design, _plainModels(lib), _viewPackages],
    because:
        'a shared widget knows no page, has the look of the design layer, '
        'leaves files and the network to the model and hands no view the model',
  ),
];

/// What playback may look up, and who may start it.
List<Rule> _playbackRules(SourceTree lib) => [
  LayerRule(
    _playback,
    mayImport: [
      Layer.anythingBut(Layer.files('library queries', [libraryQueries])),
    ],
    because: 'playback is handed its tracks and looks up no collection',
  ),
  NamesRule(
    _playback,
    barred: {
      'BrowseRepository',
      'browseRepositoryProvider',
      // The query of the database behind those of the repository.
      'getTracks',
      ..._queriesOf(lib),
    },
    // The server's answer for one track.
    allowed: const {'api.getTrack'},
    because: 'playback is handed its tracks and looks up no collection',
  ),
  NamesRule(
    Layer(
      'playback/ but the failure classifier',
      (target) =>
          _playback.holds(target) &&
          target != 'playback/source_failure_classifier.dart',
    ),
    barred: const {'databaseProvider'},
    because:
        'playback reads the database only to tell whether a track that '
        'failed is still known',
  ),
  NamesRule(
    Layer.anythingBut(
      Layer.files('the click recorder and its caller', [
        'playback/playback_requests.dart',
        'services/history/click_recorder.dart',
      ]),
    ),
    barred: const {'clickRecorderProvider'},
    because: 'only PlaybackRequests records a click',
  ),
  NamesRule(
    Layer.anythingBut(
      Layer.files('the click recorder', [
        'services/history/click_recorder.dart',
      ]),
    ),
    barred: const {'ClickRecorder'},
    because: 'the one click recorder is had from its provider',
  ),
  NamesRule(
    Layer.anythingBut(
      Layer.files('the player and its caller', [
        'playback/playback_requests.dart',
        'playback/queue_player.dart',
      ]),
    ),
    barred: const {'admitReplacement', 'activatePreparedSession'},
    because: 'playback starts only through PlaybackRequests',
  ),
];

/// The public methods of the repository in [libraryQueries].
Iterable<String> _queriesOf(SourceTree lib) => [
  for (final method in lib.files[libraryQueries]?.methods ?? <SourceMethod>[])
    if (method.type == 'BrowseRepository' && !method.name.startsWith('_'))
      method.name,
];

/// The debug-only scripted runs.
final List<Rule> _scenarioRules = [
  LayerRule(
    Layer.anythingBut(scenarioCode),
    mayImport: [Layer.anythingBut(scenarioCode)],
    because: 'the release app cannot reach the debug-only scenario code',
  ),
  LayerRule(
    scenarioCode,
    mayImport: [Layer.anythingBut(_io)],
    because: 'a scripted run stands on made-up data',
  ),
  NamesRule(
    scenarioCode,
    barred: const {
      'ApiClient',
      'HttpClient',
      'AppDatabase',
      '.now',
      '.timestamp',
      'SystemClock',
      'Stopwatch',
    },
    because: 'a scripted run shows the same thing each time, without a server',
  ),
  BaseClassRule(
    scenarioCode,
    barred: const {'ViewModel', ..._stateHolders},
    because: 'a scripted run shows the real view models',
  ),
  StandInRule(
    scenarioCode,
    base: 'ViewModel',
    otherHolders: _stateHolders,
    pages: _oldPages,
    because: 'a scripted run shows the real view models and controllers',
  ),
  BorrowedCodeRule(
    scenarioCode,
    from: Layer(
      'the model but its plain data',
      (target) => _model.holds(target) && !_models.holds(target),
    ),
    because: 'what a fake leaves out must fail, not run the real thing',
  ),
];

/// The pages from before `features/`; they go with those pages.
List<Rule> _oldPageRules(SourceTree lib) {
  final oldViews = Layer.files('the old views', oldViewFiles(lib));
  final oldUploadsViews = Layer(
    'the old uploads views',
    (target) => oldViews.holds(target) && target.startsWith('ui/uploads/'),
  );

  return [
    LayerRule(
      oldViews,
      mayImport: [Layer.anythingBut(Layer.files('commands', modelCommands))],
      because: 'a view sends its input to a controller',
    ),
    LayerRule(
      Layer.files('the old session views', oldSessionViews),
      mayImport: [Layer.anythingBut(_modelInternals)],
      because: 'the session views reach the model only through SessionControls',
    ),
    LayerRule(
      oldUploadsViews,
      mayImport: [
        Layer.anythingBut(_modelInternals),
        Layer.files('plain values', uploadsPlainValues),
      ],
      because: 'the uploads views reach the model only through UploadsControls',
    ),
    LayerRule(
      Layer.files('the old uploads controllers', oldUploadsControllers),
      mayImport: [
        Layer.anythingBut(Layer.files('files on disk', ['dart:io'])),
      ],
      because: 'the uploads controllers leave I/O to the model',
    ),
  ];
}

/// Answers which tracks, albums and artists the library holds.
const libraryQueries = 'repositories/browse_repository.dart';

/// What only the files `importers` of lib/ may import: a file, or everything
/// whose URI starts with `target`.
const soleImporters = [
  (
    importers: {'playback/just_audio_engine.dart'},
    target: 'package:just_audio/',
    because: 'the app plays through PlaybackEngine',
  ),
  (
    importers: {'playback/audio_session_port.dart'},
    target: 'package:audio_session/',
    because: 'the app reaches the audio session through AudioSessionPort',
  ),
  (
    importers: {
      'main.dart',
      'playback/audio_service_bridge.dart',
      'playback/playback_wiring.dart',
    },
    target: 'package:audio_service/',
    because:
        'it brings a widget, and the app reaches the media controls of the '
        'system through MediaCommands',
  ),
  (
    importers: {'services/external_browser.dart'},
    target: 'package:url_launcher',
    because: 'the app opens links through ExternalBrowser',
  ),
  (
    importers: {'services/external_links.dart'},
    target: 'services/external_browser.dart',
    because: 'the app opens links through ExternalLinks',
  ),
  (
    importers: {'services/lastfm/lastfm_links.dart'},
    target: 'services/external_links.dart',
    because: 'the only links the app opens are the checked Last.fm ones',
  ),
  (
    importers: {'services/download_providers.dart'},
    target: 'package:flutter_riverpod/legacy.dart',
    because: 'the download manager is still a ChangeNotifier',
  ),
];

const _stateHolders = {
  'Notifier',
  'AsyncNotifier',
  'StreamNotifier',
  'StateNotifier',
  'ChangeNotifier',
  'ValueNotifier',
};

/// The files of `features/` that are view models or work for one:
/// - each file declaring a class that extends `ViewModel`;
/// - each file of the same feature that one of those imports, and so on;
/// - each file that reaches nothing but those, plain models and packages
///   without widgets, files, network or database, such as the public file that
///   exports a view model.
///
/// Every other file is a view, so logic written without the base class cannot
/// import the model.
Set<String> viewModelFiles(SourceTree lib) {
  final found = _viewModelFilesOf(lib, _features);
  final files = [
    for (final file in lib.files.values)
      if (_features.holds(file.path)) file,
  ];
  final plainModels = _plainModels(lib);
  // Each round may let in a file that only reaches those of the round before.
  int before;
  do {
    before = found.length;
    for (final file in files) {
      final isHeadless = file.targets.every(
        (target) =>
            found.contains(target) ||
            plainModels.holds(target) ||
            _handedPackages.holds(target),
      );
      if (isHeadless) found.add(file.path);
    }
  } while (found.length > before);
  return found;
}

/// The files of [layer] that declare a class extending `ViewModel`, and those
/// of the same feature that one of them imports, and so on.
Set<String> _viewModelFilesOf(SourceTree lib, Layer layer) {
  final found = <String>{};
  void addWithImports(SourceFile file) {
    if (!found.add(file.path)) return;
    for (final target in file.targets) {
      final imported = lib.files[target];
      if (imported != null && imported.feature == file.feature) {
        addWithImports(imported);
      }
    }
  }

  for (final file in lib.files.values) {
    if (layer.holds(file.path) &&
        file.classes.any(
          (type) => lib.ancestorsOf(type).contains('ViewModel'),
        )) {
      addWithImports(file);
    }
  }
  return found;
}

/// The files of `ui/`, outside the design layer and the shared widgets, that
/// declare no controller. A controller is a class that is a `ChangeNotifier` or
/// implements a `...Controls` interface.
Set<String> oldViewFiles(SourceTree lib) => {
  for (final file in lib.files.values)
    if (file.path.startsWith('ui/') &&
        !_design.holds(file.path) &&
        !_common.holds(file.path) &&
        !file.classes.any(
          (type) =>
              lib.ancestorsOf(type).contains('ChangeNotifier') ||
              type.interfaces.any((base) => base.name.endsWith('Controls')),
        ))
      file.path,
};

final _io = Layer(
  'the network and storage',
  (target) => const [
    'dart:io',
    'database/',
    'package:drift',
    'package:file/',
    'package:file_selector',
    'package:flutter_cache_manager',
    'package:flutter_secure_storage',
    'package:http/',
    'package:path_provider',
    'package:shared_preferences',
    'package:sqlite3',
  ].any(target.startsWith),
);

final _modelInternals = Layer(
  'services, API, repositories and database',
  (target) => const [
    'services/',
    'api/',
    'repositories/',
    'database/',
  ].any(target.startsWith),
);

/// The files whose code acts on the model or holds its I/O.
const modelCommands = {
  'services/session_service.dart',
  'services/local_reset_service.dart',
  'services/credential_store.dart',
  'services/server_binding_gate.dart',
  'api/auth_api.dart',
  'api/api_client_provider.dart',
  'repositories/server_binding_repository.dart',
  'database/database.dart',
};

const oldSessionViews = {
  'ui/server_address_page.dart',
  'ui/login_page.dart',
  'ui/create_account_page.dart',
  'ui/startup_gate.dart',
  'ui/session/session_host.dart',
  'ui/widgets/server_blocked_banner.dart',
  'ui/settings/credential_storage_diagnostics_view.dart',
};

const oldUploadsControllers = {
  'ui/uploads/uploads_controller.dart',
  'ui/uploads/upload_review_controller.dart',
};

/// Services the uploads views may import: values and constants, no I/O.
const uploadsPlainValues = {
  'services/uploads/uploads_overview.dart',
  'services/uploads/upload_zip_children.dart',
  'services/uploads/upload_folder_walk.dart',
  'services/uploads/upload_cancel_text.dart',
  'services/uploads/upload_review_rules.dart',
};
