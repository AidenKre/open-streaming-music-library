import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/scenarios/fakes/queue_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The Queue tab with its real view model, over a queue in memory.
///
/// - `queue_tab`: both groups, one track taken out, those added by hand
///   cleared, and these put back by Undo.
/// - `queue_empty`: nothing plays.
List<Scenario> queueScenarios() => const [
  Scenario(name: 'queue_tab', open: _tab),
  Scenario(name: 'queue_empty', open: _empty),
];

/// The entry of 'Tidewater', the third track that was added.
const _tidewater = 23;

ScenarioScreen _tab() {
  late final WidgetRef ref;
  ToastMessage? toast;
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(QueueCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(ref.read(queueCommandsProvider(.tab))),
  );

  return ScenarioScreen(
    home: const QueuePage(),
    overrides: ScenarioQueue().overrides,
    opener: (context, screenRef) {
      ref = screenRef
        ..listenManual(effectsQueueProvider, (_, queue) {
          if (queue.lastOrNull?.effect case ToastEffect(toast: final shown)) {
            toast = shown;
          }
        });
      return SwitchOpener(context, screenRef);
    },
    steps: [
      const ScenarioStep(label: 'Both groups', action: 'open'),
      step(
        'One taken out',
        action: 'press the x of Tidewater',
        press: (commands) => commands.removeRow(_tidewater),
      ),
      step(
        'Cleared',
        action: 'press Clear',
        press: (commands) => commands.pressClear(),
      ),
      ScenarioStep(
        label: 'Put back',
        action: 'press Undo',
        run: () async => toast!.action!.onPressed(),
      ),
    ],
  );
}

ScenarioScreen _empty() => ScenarioScreen(
  home: const QueuePage(),
  overrides: ScenarioQueue.empty().overrides,
  steps: const [ScenarioStep(label: 'Nothing queued', action: 'open')],
);
