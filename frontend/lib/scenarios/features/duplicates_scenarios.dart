import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/duplicates/duplicates.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/scenarios/fakes/deletion_fakes.dart';
import 'package:frontend/scenarios/fakes/duplicates_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// Possible duplicates with its real view models over pairs in memory.
///
/// - `duplicates`: the first pair, then its copy A plays, the next pair, that
///   one set aside, the Dismissed list, and the pair restored.
/// - `duplicates_deleting`: the first pair as a deletion of one of its copies
///   is handed over.
List<Scenario> duplicatesScenarios() => const [
  Scenario(name: 'duplicates', open: _run),
  Scenario(name: 'duplicates_deleting', open: _deleting),
];

ScenarioScreen _screen(
  ScenarioDuplicates duplicates, {
  required ScenarioDeletions deletions,
  required String label,
  required List<ScenarioStep> Function(WidgetRef Function() ref) then,
}) {
  late WidgetRef ref;
  return ScenarioScreen(
    home: const DuplicatesPage(),
    overrides: [...deletions.overrides, ...duplicates.overrides],
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      ScenarioStep(label: label, action: 'open'),
      ...then(() => ref),
    ],
  );
}

ScenarioScreen _run() => _screen(
  ScenarioDuplicates(),
  deletions: ScenarioDeletions(),
  label: 'Possible duplicates',
  then: (ref) {
    DuplicatesState page() => ref().read(duplicatesStateProvider);
    DuplicatesCommands commands() => ref().read(duplicatesCommandsProvider);
    ScenarioStep step(String label, String action, void Function() run) =>
        ScenarioStep(label: label, action: action, run: () async => run());
    return [
      step(
        'Listening',
        'play copy A',
        () => ref()
            .read(copyActionsCommandsProvider)
            .pressPreview(page().pair!.a.id),
      ),
      step('Next pair', 'press next', () => commands().pressNext()),
      step(
        'Set aside',
        'press Not duplicates',
        () => commands().pressSetAside(page().pair!.id),
      ),
      step(
        'Dismissed',
        'choose Dismissed',
        () => commands().setFilter(DuplicatePairStatus.dismissed),
      ),
      step(
        'Restored',
        'press Restore',
        () => commands().pressRestore(page().pair!.id),
      ),
    ];
  },
);

ScenarioScreen _deleting() {
  final duplicates = ScenarioDuplicates();
  final deletions = ScenarioDeletions();
  return _screen(
    duplicates,
    deletions: deletions,
    label: 'Before a deletion',
    then: (_) => [
      ScenarioStep(
        label: 'Deleting',
        action: 'hand a deletion over',
        run: () async {
          final copy = duplicates.deletedCopy;
          final preview = await deletions.preview([
            DeletionCandidate(copy.uuidId, copy.revision),
          ]);
          await deletions.submit(preview, confirmedCount: 1);
        },
      ),
    ],
  );
}
