import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/library/library.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Library page with its real view model, over the sample library.
///
/// - `library_tabs`: the artists, the albums, another order of these, and the
///   menu of one.
/// - `library_search`: a search that finds albums, one that finds none, and
///   the end of the search.
/// - `library_downloaded`: the Downloaded filter turned on and off.
/// - `library_offline`: what is on the device, and then everything.
List<Scenario> libraryScenarios() => const [
  Scenario(name: 'library_tabs', open: _tabs),
  Scenario(name: 'library_search', open: _search),
  Scenario(name: 'library_downloaded', open: _downloaded),
  Scenario(name: 'library_offline', open: _offline),
];

class _Page {
  late final WidgetRef ref;

  /// Presses what [press] does on the page.
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(LibraryCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(ref.read(libraryCommandsProvider)),
  );
}

/// The page over [items], and the steps that [stepsOf] makes with it.
ScenarioScreen _screen(
  ScenarioItems items,
  List<ScenarioStep> Function(_Page page) stepsOf,
) {
  final page = _Page();
  return ScenarioScreen(
    home: const LibraryPage(),
    overrides: items.overrides,
    opener: (context, ref) {
      page.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: stepsOf(page),
  );
}

ScenarioScreen _tabs() => _screen(
  ScenarioItems(),
  (page) => [
    const ScenarioStep(label: 'Artists', action: 'open'),
    page.step(
      'Albums',
      action: 'press Albums',
      press: (commands) => commands.pressTab(.albums),
    ),
    page.step(
      'By title',
      action: 'choose Title',
      press: (commands) => commands.chooseSort(.title),
    ),
    page.step(
      'Album menu',
      action: 'press an album for long',
      press: (commands) => commands.longPressRow(
        AlbumItem(sampleLibrary.albumCalled('Cinder Road')).id,
        const Rect.fromLTWH(16, 340, 174, 226),
      ),
    ),
  ],
);

ScenarioScreen _search() => _screen(
  ScenarioItems(),
  (page) => [
    page.step(
      'Found',
      action: 'press Albums and search for light',
      press: (commands) => commands
        ..pressTab(.albums)
        ..submitSearchText('light'),
    ),
    page.step(
      'No match',
      action: 'search for quasar',
      press: (commands) => commands.submitSearchText('quasar'),
    ),
    page.step(
      'All',
      action: 'clear the search',
      press: (commands) => commands.clearSearchText(),
    ),
  ],
);

ScenarioScreen _downloaded() => _screen(
  ScenarioItems(),
  (page) => [
    page.step(
      'Downloaded',
      action: 'press Downloaded',
      press: (commands) => commands.pressDownloaded(),
    ),
    page.step(
      'Everything',
      action: 'press Downloaded again',
      press: (commands) => commands.pressDownloaded(),
    ),
  ],
);

ScenarioScreen _offline() => _screen(
  ScenarioItems(isOffline: true),
  (page) => [
    const ScenarioStep(label: 'Offline', action: 'open'),
    page.step(
      'Everything offline',
      action: 'press Downloaded',
      press: (commands) => commands.pressDownloaded(),
    ),
  ],
);
