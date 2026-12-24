import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/press.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// `album_row`: the page of 'Salt and Signal' of the sample library with its
/// real view model. The first shot, 'Album', is the page as it opens. For 'Row
/// menu' the menu of the track 'Soft Moon' is opened, and for 'Playing' that is
/// closed and the row of 'Salt Line' pressed, which is then the one that plays.
List<Scenario> albumScenarios() => const [
  Scenario(name: 'album_row', open: _row),
];

const _saltAndSignal = AlbumScope(artistId: 1, albumId: 1);

ScenarioScreen _row() {
  final [saltLine, _, _, softMoon, ...] = sampleLibrary.tracksOf(
    sampleLibrary.albums.first,
  );
  late WidgetRef ref;
  return ScenarioScreen(
    home: const AlbumPage(album: _saltAndSignal),
    overrides: ScenarioItems(playing: sampleLibrary.playing).overrides,
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      const ScenarioStep(label: 'Album', action: 'open'),
      ScenarioStep(
        label: 'Row menu',
        action: 'open the menu',
        run: () async => ref
            .read(albumCommandsProvider(_saltAndSignal))
            .pressRowMore(
              softMoon.uuidId,
              const Rect.fromLTWH(16, 180, 358, 48),
            ),
      ),
      ScenarioStep(
        label: 'Playing',
        action: 'play a track',
        run: () async {
          final menu = LibraryItemSubject(TrackScope(softMoon));
          ref.read(itemMenuCommandsProvider(menu)).pressDismiss();
          pressButton(AlbumPage.rowKey(saltLine.uuidId));
        },
      ),
    ],
  );
}
