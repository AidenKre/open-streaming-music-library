import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/player/player.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/queue_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';

/// The page of the player with its real view models, over a queue in memory.
///
/// - `player_page`: a stream of the album plays, is paused, and the next track,
///   a download, loads and then plays.
/// - `player_nothing_playing`: no track and nothing in the queue.
List<Scenario> playerScenarios() => const [
  Scenario(name: 'player_page', open: _page),
  Scenario(name: 'player_nothing_playing', open: _nothingPlaying),
];

/// The entry of 'Glass Harbour', the first track that was added.
const _glassHarbour = 21;

/// What the page reads of the library.
List<Override> _library() {
  final items = ScenarioItems();
  return [
    albumSummaryProvider.overrideWith(
      (_, album) => Stream.value(items.summaryOf(album)),
    ),
    libraryCatalogSyncedProvider.overrideWith((_) => true),
    libraryTrackCountProvider.overrideWithValue(
      AsyncData(sampleLibrary.tracks.length),
    ),
  ];
}

ScenarioScreen _page() {
  final queue = ScenarioQueue();
  return ScenarioScreen(
    home: const PlayerPage(),
    overrides: [...queue.overrides, ..._library()],
    steps: [
      const ScenarioStep(label: 'Playing', action: 'open'),
      ScenarioStep(
        label: 'Paused',
        action: 'the player is paused',
        run: () async => queue.pause(),
      ),
      ScenarioStep(
        label: 'Loading',
        action: 'the next track is loading',
        run: () async => queue.skipTo(_glassHarbour),
      ),
      ScenarioStep(
        label: 'Next track',
        action: 'the next track plays',
        run: () async => queue.endLoading(),
      ),
    ],
  );
}

ScenarioScreen _nothingPlaying() => ScenarioScreen(
  home: const PlayerPage(),
  overrides: [...ScenarioQueue.empty().overrides, ..._library()],
  steps: const [ScenarioStep(label: 'Nothing playing', action: 'open')],
);
