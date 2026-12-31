import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The page of Mira Velde of the sample library with its real view model.
///
/// - `artist_page`: the overview, all albums, another order of these, the
///   overview again, and the menu of a single.
/// - `artist_offline`: what is on the device, and all of its tracks.
List<Scenario> artistScenarios() => const [
  Scenario(name: 'artist_page', open: _page),
  Scenario(name: 'artist_offline', open: _offline),
];

const _miraVelde = ArtistScope(artistId: 1);

class _Page {
  late final WidgetRef ref;

  /// Presses what [press] does on the page.
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(ArtistCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(ref.read(artistCommandsProvider(_miraVelde))),
  );
}

/// The page over [items], and the steps that [stepsOf] makes with it.
ScenarioScreen _screen(
  ScenarioItems items,
  List<ScenarioStep> Function(_Page page) stepsOf,
) {
  final page = _Page();
  return ScenarioScreen(
    home: const ArtistPage(artist: _miraVelde),
    overrides: items.overrides,
    opener: (context, ref) {
      page.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: stepsOf(page),
  );
}

ScenarioScreen _page() => _screen(
  ScenarioItems(playing: sampleLibrary.playing),
  (page) => [
    const ScenarioStep(label: 'Artist', action: 'open'),
    page.step(
      'All albums',
      action: 'press the heading Albums',
      press: (commands) => commands.setSection(.albums),
    ),
    page.step(
      'By title',
      action: 'choose Title',
      press: (commands) => commands.setSort(.title),
    ),
    page.step(
      'Overview',
      action: 'press Back',
      press: (commands) => commands.pressBack(),
    ),
    page.step(
      'Single menu',
      action: 'press a single for long',
      press: (commands) => commands.longPressRow(
        sampleLibrary.trackCalled('Tin Lantern').uuidId,
        const Rect.fromLTWH(18, 428, 264, 68),
      ),
    ),
  ],
);

ScenarioScreen _offline() => _screen(
  ScenarioItems(isOffline: true),
  (page) => [
    const ScenarioStep(label: 'Offline', action: 'open'),
    page.step(
      'All tracks offline',
      action: 'press the heading Tracks',
      press: (commands) => commands.setSection(.tracks),
    ),
  ],
);
