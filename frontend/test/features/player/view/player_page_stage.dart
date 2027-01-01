import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../../helpers/pump_app.dart';
import '../../../ui/design/page_stage.dart' show compactWindow;
import '../../queue/view/queue_stage.dart' show QueueStage;
import '../../queue/view/sample_queue.dart' show sampleQueueOf;
import '../fake_player_commands.dart';
import 'player_stage.dart';

/// The facts of the approved pages, as far as the app has them.
const sampleFacts = PlayerFacts(
  format: 'FLAC · 44.1 kHz',
  place: 'Track 2 of 11',
  album: ['Mira Velde', '2019', '11 tracks', '41 min'],
);

const noFacts = PlayerFacts(format: null, place: null, album: []);

/// What the approved pages have in the queue of the player: no row for the
/// current track.
final samplePlayerQueue = sampleQueueOf(
  sampleLibrary.queue,
  current: -1,
  place: const QueuePlace(0, 0),
);

/// The page of the player over fakes: it shows the states it is handed and
/// records the commands of the player.
class PlayerPageStage {
  PlayerPageStage(
    this._tester,
    PlayerState state, {
    this.facts = sampleFacts,
    QueueState? queue,
  }) : _state = testValue(state),
       _queue = queue ?? samplePlayerQueue;

  final WidgetTester _tester;
  final PlayerFacts facts;
  final NotifierProvider<TestValue<PlayerState>, PlayerState> _state;
  final QueueState _queue;
  final commands = FakePlayerCommands();

  List<Override> get _overrides => [
    playerStateProvider.overrideWithBuild((ref, _) => ref.watch(_state)),
    playerPositionProvider.overrideWithBuild((_, _) => samplePosition),
    playerCommandsProvider.overrideWithValue(commands),
    ...factsAndQueue(_tester, facts: facts, queue: _queue),
  ];

  Future<void> show({Size window = compactWindow, bool motion = false}) =>
      pumpApp(
        _tester,
        const PlayerPage(),
        surface: window,
        overrides: _overrides,
        wrap: (page, overrides) => ProviderScope(
          key: UniqueKey(),
          overrides: overrides,
          child: playerApp(page, motion: motion),
        ),
      );

  /// The view model hands out [state], and the next frame is drawn.
  Future<void> hand(PlayerState state) {
    ProviderScope.containerOf(
      _tester.element(find.byType(PlayerPage)),
    ).read(_state.notifier).set(state);
    return _tester.pump();
  }
}

/// What the page shows besides the player itself.
List<Override> factsAndQueue(
  WidgetTester tester, {
  PlayerFacts facts = sampleFacts,
  QueueState? queue,
}) => [
  playerFactsProvider.overrideWithValue(facts),
  ...QueueStage(
    tester,
    queue ?? samplePlayerQueue,
    placement: .player,
  ).stateOverrides,
];

/// Scrolls the page of a layout that is not wide to [offset].
Future<void> scrollPlayerTo(WidgetTester tester, double offset) {
  tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(PlayerPage),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position
      .jumpTo(offset);
  return tester.pump();
}
