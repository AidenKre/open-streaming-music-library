import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/scenarios/fakes/deletion_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The review of a deletion with its real view model, opened as a page of the
/// app opens it, over a page that has nothing but its title.
///
/// - `deletion_one`: of one track, which is handed over.
/// - `deletion_several`: of three tracks, with a wrong number, one that changed
///   on the server and is taken over, one that is removed, and the right
///   number.
List<Scenario> deletionReviewScenarios() => const [
  Scenario(name: 'deletion_one', open: _one),
  Scenario(name: 'deletion_several', open: _several),
];

final _tracks = sampleLibrary.deleting;

ScenarioScreen _one() {
  final review = _Review(1, ScenarioDeletions());
  return review.screen([
    review.opens(),
    review.step('Handed over', 'delete', (it) => it.pressDelete()),
  ]);
}

ScenarioScreen _several() {
  final [_, second, third] = _tracks;
  final review = _Review(
    3,
    ScenarioDeletions(newerRevisions: {second.uuidId: 2}),
  );
  return review.screen([
    review.opens(),
    review.step(
      'Taken over',
      'refresh the track that changed',
      (it) => it.pressRefresh(second.uuidId),
    ),
    review.step('Wrong number', 'type 4', (it) => it.typeNumber('4')),
    review.step(
      'One removed',
      'remove a track',
      (it) => it.pressRemove(third.uuidId),
    ),
    review.step('Right number', 'type 2', (it) => it.typeNumber('2')),
    review.step('Handed over', 'delete', (it) => it.pressDelete()),
  ]);
}

/// The review of the first [count] tracks, opened by the app's switch.
class _Review {
  _Review(int count, this._deletions)
    : _request = DeletionRequest([
        for (final track in _tracks.take(count))
          SelectedTrack(uuid: track.uuidId, baseRevision: 1),
      ]);

  final DeletionRequest _request;
  final ScenarioDeletions _deletions;
  late WidgetRef _ref;

  ScenarioScreen screen(List<ScenarioStep> steps) => ScenarioScreen(
    home: const PageTemplate(
      PageSpec(
        exit: .back,
        title: PageTitle('Manage library', kind: .item),
        body: [],
      ),
    ),
    overrides: _deletions.overrides,
    opener: _opener,
    steps: steps,
  );

  DestinationOpener _opener(BuildContext context, WidgetRef ref) {
    _ref = ref;
    return SwitchOpener(context, ref);
  }

  ScenarioStep opens() => ScenarioStep(
    label: 'Review',
    action: 'open the review',
    run: () async =>
        _ref.read(effectsCommandsProvider).open(OpenDeletionReview(_request)),
  );

  ScenarioStep step(
    String label,
    String action,
    void Function(DeletionReviewCommands commands) press,
  ) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(_ref.read(deletionReviewCommandsProvider(_request))),
  );
}
