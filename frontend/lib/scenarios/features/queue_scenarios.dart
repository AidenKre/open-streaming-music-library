import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/scenarios/fakes/queue_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Queue tab with its real view model, over a queue in memory.
///
/// - `queue_tab`: both groups, one track taken out, those added by hand
///   cleared, and these put back as Undo does.
/// - `queue_empty`: nothing plays.
List<Scenario> queueScenarios() => const [
  Scenario(name: 'queue_tab', open: _tab),
  Scenario(name: 'queue_empty', open: _empty),
];

/// The entry of 'Tidewater', the third track that was added.
const _tidewater = 23;

ScenarioScreen _tab() {
  final queue = ScenarioQueue();
  late final WidgetRef ref;
  late final void Function() undo;
  return ScenarioScreen(
    home: const QueuePage(),
    overrides: queue.overrides,
    opener: (context, screenRef) {
      ref = screenRef;
      return SwitchOpener(context, screenRef);
    },
    steps: [
      const ScenarioStep(label: 'Both groups', action: 'open'),
      ScenarioStep(
        label: 'One taken out',
        action: 'Tidewater leaves the queue',
        run: () async => queue.remove(_tidewater),
      ),
      ScenarioStep(
        label: 'Cleared',
        action: 'the added tracks are cleared',
        run: () async {
          undo = queue.clearAdded();
          ref
              .read(effectsCommandsProvider)
              .showToast(
                ToastMessage(
                  '4 added tracks cleared.',
                  action: ToastAction(.undo, onPressed: undo),
                ),
              );
        },
      ),
      ScenarioStep(
        label: 'Put back',
        action: 'the added tracks are put back',
        run: () async => undo(),
      ),
    ],
  );
}

ScenarioScreen _empty() => ScenarioScreen(
  home: const QueuePage(),
  overrides: ScenarioQueue.empty().overrides,
  steps: const [ScenarioStep(label: 'Nothing queued', action: 'open')],
);
