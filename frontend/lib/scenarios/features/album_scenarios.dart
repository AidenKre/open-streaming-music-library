import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/press.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The page of 'Salt and Signal' of the sample library with its real view
/// model. Of its 11 tracks 4 are on the device.
///
/// - `album_row`: the page as it opens, the menu of a track, and another track
///   that starts to play.
/// - `album_select`: three tracks are selected and played next, which ends the
///   select mode with a toast.
/// - `album_downloads`: a part is on the device, the question before that is
///   deleted, nothing, and all.
/// - `album_offline`: what can still play, and select mode.
List<Scenario> albumScenarios() => const [
  Scenario(name: 'album_row', open: _row),
  Scenario(name: 'album_select', open: _select),
  Scenario(name: 'album_downloads', open: _downloads),
  Scenario(name: 'album_offline', open: _offline),
];

final _saltAndSignal = AlbumItem(
  sampleLibrary.albumCalled('Salt and Signal'),
).scope;

String _uuidOf(String title) => sampleLibrary.trackCalled(title).uuidId;

/// The page over [items], and the steps that [stepsOf] makes with what the page
/// commands.
ScenarioScreen _screen(
  ScenarioItems items,
  List<ScenarioStep> Function(_Page page) stepsOf,
) {
  final page = _Page();
  return ScenarioScreen(
    home: AlbumPage(album: _saltAndSignal),
    overrides: items.overrides,
    opener: (context, ref) {
      page.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: stepsOf(page),
  );
}

class _Page {
  late final WidgetRef ref;

  AlbumCommands get commands => ref.read(albumCommandsProvider(_saltAndSignal));

  /// Presses what [press] does on the page.
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(AlbumCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(commands),
  );
}

ScenarioScreen _row() {
  final softMoon = sampleLibrary.trackCalled('Soft Moon');
  return _screen(
    ScenarioItems(playing: sampleLibrary.playing),
    (page) => [
      const ScenarioStep(label: 'Album', action: 'open'),
      page.step(
        'Row menu',
        action: 'open the menu',
        press: (commands) => commands.pressRowMore(
          softMoon.uuidId,
          const Rect.fromLTWH(16, 180, 358, 48),
        ),
      ),
      ScenarioStep(
        label: 'Playing',
        action: 'play a track',
        run: () async {
          final menu = LibraryItemSubject(TrackScope(softMoon));
          page.ref.read(itemMenuCommandsProvider(menu)).pressDismiss();
          pressButton(AlbumPage.rowKey(_uuidOf('Salt Line')));
        },
      ),
    ],
  );
}

ScenarioScreen _select() => _screen(
  ScenarioItems(playing: sampleLibrary.playing),
  (page) => [
    page.step(
      'Selecting',
      action: 'press Select',
      press: (commands) => commands.pressSelect(),
    ),
    page.step(
      'Three tracks',
      action: 'press three rows',
      press: (commands) => [
        for (final title in ['Hollow Road', 'Salt Line', 'Soft Moon'])
          commands.tapRow(_uuidOf(title)),
      ],
    ),
    page.step(
      'Plays next',
      action: 'press Play next',
      press: (commands) => commands.pressPlayNext(),
    ),
  ],
);

ScenarioScreen _downloads() => _screen(
  ScenarioItems(),
  (page) => [
    const ScenarioStep(label: 'A part', action: 'open'),
    page.step(
      'Question',
      action: 'press Delete downloads',
      press: (commands) => commands.pressDeleteDownloads(),
    ),
    ScenarioStep(
      label: 'None',
      action: 'delete',
      run: () async {
        final question = page.ref.read(activePromptProvider)!;
        page.ref.read(promptCommandsProvider).confirm(question);
      },
    ),
    page.step(
      'All',
      action: 'press Download album',
      press: (commands) => commands.pressDownload(),
    ),
  ],
);

ScenarioScreen _offline() => _screen(
  ScenarioItems(isOffline: true),
  (page) => [
    const ScenarioStep(label: 'Offline', action: 'open'),
    page.step(
      'Selecting offline',
      action: 'press Select and a row',
      press: (commands) => commands
        ..pressSelect()
        ..tapRow(_uuidOf('Salt Line')),
    ),
  ],
);
