import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/upload_review/upload_review.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';
import 'package:frontend/scenarios/fakes/edit_fakes.dart';
import 'package:frontend/scenarios/fakes/upload_review_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The review of an upload with its real view model.
///
/// - `upload_review_import`: a changed title, the switch, the preview, and the
///   import of the second file, after which the review is back at the first,
///   which still waits.
/// - `upload_review_duplicates`: both answers about a possible duplicate.
/// - `upload_review_failed`: the files cannot be read, and then they are.
List<Scenario> uploadReviewScenarios() => const [
  Scenario(name: 'upload_review_import', open: _import),
  Scenario(name: 'upload_review_duplicates', open: _duplicates),
  Scenario(name: 'upload_review_failed', open: _failed),
];

final _opened = OpenUploadReview(batchUuid: 'scenario-batch');

ScenarioScreen _screen(
  ScenarioUploadReview review,
  List<ScenarioStep> Function(_Page page) stepsOf,
) {
  final page = _Page();
  return ScenarioScreen(
    home: UploadReviewPage(opened: _opened),
    overrides: [...review.overrides, ...ScenarioEdits().overrides],
    opener: (context, ref) {
      page.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: [
      const ScenarioStep(label: 'Review', action: 'open'),
      ...stepsOf(page),
    ],
  );
}

class _Page {
  late final WidgetRef ref;

  UploadReviewCommands get _commands =>
      ref.read(uploadReviewCommandsProvider(_opened));

  ShownFile get _shown =>
      ref.read(uploadReviewStateProvider(_opened)).file!.shown;

  /// Presses what [press] does on the page.
  ScenarioStep step(
    String label, {
    required String action,
    required void Function(UploadReviewCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () async => press(_commands),
  );

  ScenarioStep answers(String label, DuplicateAnswer answer) => ScenarioStep(
    label: label,
    action: 'press ${answer.label}',
    run: () async => ref
        .read(duplicateChoicesCommandsProvider(_opened))
        .pressAnswer(_shown, answer),
  );

  ScenarioStep confirms(String label) => step(
    label,
    action: 'press Confirm and import',
    press: (commands) => commands.pressConfirm(_shown),
  );
}

ScenarioScreen _import() => _screen(
  ScenarioUploadReview(),
  (page) => [
    page.step(
      'Changed',
      action: 'change the title and turn the switch',
      press: (commands) => commands
        ..changeTag('title', 'Late Rain II')
        ..setWritesTags(writesTags: true),
    ),
    page.step(
      'Previewing',
      action: 'press Play this file',
      press: (commands) => commands.pressPreview(),
    ),
    page.step(
      'Next file',
      action: 'press Next',
      press: (commands) => commands.pressNext(),
    ),
    page.confirms('Imported'),
  ],
);

ScenarioScreen _duplicates() => _screen(
  ScenarioUploadReview(),
  (page) => [
    page.answers('One answered', DuplicateAnswer.importAsSeparateTrack),
    page.answers('Both answered', DuplicateAnswer.importBoth),
  ],
);

ScenarioScreen _failed() => _screen(
  ScenarioUploadReview(failsOnce: true),
  (page) => [
    page.step(
      'Read',
      action: 'press Try again',
      press: (commands) => commands.pressTryAgain(),
    ),
  ],
);
