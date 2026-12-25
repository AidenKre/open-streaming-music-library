import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/recently_played_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// What was played of the sample library, with the real view model.
///
/// - `recently_played_page`: the four sections, a track pressed to play, only
///   what is downloaded, and the menu of an album.
/// - `recently_played_albums`: all albums, and only the downloaded ones.
/// - `recently_played_tracks`: all tracks, another one pressed to play, and
///   the menu of a track.
/// - `recently_played_offline`: what is on the device, and then everything.
List<Scenario> recentlyPlayedScenarios() => const [
  Scenario(name: 'recently_played_page', open: _overview),
  Scenario(name: 'recently_played_albums', open: _albums),
  Scenario(name: 'recently_played_tracks', open: _tracks),
  Scenario(name: 'recently_played_offline', open: _offline),
];

/// Where the menu of a pressed item opens.
const _anchor = Rect.fromLTWH(16, 420, 108, 160);

class _Page {
  _Page(this.place);

  final RecentlyPlayedPagePlace place;
  late final WidgetRef ref;

  /// Presses what [press] does on the page.
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(RecentlyPlayedCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(ref.read(recentlyPlayedCommandsProvider(place))),
  );
}

/// The page of [place] over [items], and the steps that [stepsOf] makes with
/// it.
ScenarioScreen _screen(
  RecentlyPlayedPagePlace place,
  ScenarioItems items,
  List<ScenarioStep> Function(_Page page) stepsOf,
) {
  final page = _Page(place);
  return ScenarioScreen(
    home: RecentlyPlayedPage(place: place),
    overrides: [...items.overrides, ...ScenarioRecents(items).overrides],
    opener: (context, ref) {
      page.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: stepsOf(page),
  );
}

ScenarioItems _items() => ScenarioItems(playing: sampleLibrary.playing);

ScenarioScreen _overview() => _screen(
  const RecentlyPlayedOverview(),
  _items(),
  (page) => [
    const ScenarioStep(label: 'Recently played', action: 'open'),
    page.step(
      'Another track plays',
      action: 'press the second track',
      press: (commands) =>
          commands.tapRow(.tracks, sampleLibrary.tracks.first.uuidId),
    ),
    page.step(
      'Downloaded only',
      action: 'press Downloaded',
      press: (commands) => commands.pressDownloaded(),
    ),
    page.step(
      'Album menu',
      action: 'press the first album for long',
      press: (commands) => commands.longPressRow(
        .albums,
        '${sampleLibrary.albums.first.id}',
        _anchor,
      ),
    ),
  ],
);

ScenarioScreen _albums() => _screen(
  const RecentlyPlayedFullList(.albums),
  _items(),
  (page) => [
    const ScenarioStep(label: 'All albums', action: 'open'),
    page.step(
      'Downloaded albums',
      action: 'press Downloaded',
      press: (commands) => commands.pressDownloaded(),
    ),
  ],
);

ScenarioScreen _tracks() => _screen(
  const RecentlyPlayedFullList(.tracks),
  _items(),
  (page) => [
    const ScenarioStep(label: 'All tracks', action: 'open'),
    page.step(
      'Another track plays',
      action: 'press the second track',
      press: (commands) =>
          commands.tapRow(.tracks, sampleLibrary.tracks.first.uuidId),
    ),
    page.step(
      'Track menu',
      action: 'press "..." of the first track',
      press: (commands) => commands.pressRowMore(
        .tracks,
        sampleLibrary.playing.uuidId,
        const Rect.fromLTWH(0, 260, 390, 52),
      ),
    ),
  ],
);

ScenarioScreen _offline() => _screen(
  const RecentlyPlayedOverview(),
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
