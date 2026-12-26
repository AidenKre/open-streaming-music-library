import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/deletion_review/deletion_review.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../../helpers/fake_deletion_review_commands.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/reduced_motion.dart';
import '../../../helpers/test_container.dart';
import '../../../ui/design/covered_page_sample.dart';
import '../../../ui/design/panel_stage.dart' show compactWindow, wideWindow;
import '../../../ui/design/sample_pictures.dart' show sampleCover;

final shownRequest = DeletionRequest(const [
  SelectedTrack(uuid: 'a', baseRevision: 5),
]);

/// The state and the commands of every review.
List<Override> reviewFakes(
  FakeDeletionReviewCommands commands,
  DeletionReviewState Function(Ref ref) state,
) => [
  deletionReviewStateProvider.overrideWithBuild((ref, _) => state(ref)),
  deletionReviewCommandsProvider.overrideWith((_, _) => commands),
];

/// An app with a page, over which [openDeletionReview] opens the review. The
/// test says what its state is.
class DeletionReviewStage {
  factory DeletionReviewStage(WidgetTester tester, DeletionReviewState first) {
    final commands = FakeDeletionReviewCommands();
    final state = testValue(first);
    final container = testContainer(
      overrides: reviewFakes(commands, (ref) => ref.watch(state)),
    );
    return DeletionReviewStage._(tester, container, commands, state);
  }

  DeletionReviewStage._(
    this._tester,
    this._container,
    this.commands,
    this._state,
  );

  final WidgetTester _tester;
  final ProviderContainer _container;
  final FakeDeletionReviewCommands commands;
  final NotifierProvider<TestValue<DeletionReviewState>, DeletionReviewState>
  _state;
  late WidgetRef _ref;

  set state(DeletionReviewState state) =>
      _container.read(_state.notifier).set(state);

  bool get isShown => find.byType(Sheet).evaluate().isNotEmpty;

  /// Shows the page and opens the review from it.
  Future<void> open({Size window = compactWindow}) async {
    _tester.view
      ..devicePixelRatio = 1
      ..physicalSize = window;
    addTearDown(_tester.view.reset);
    reduceMotion(_tester);
    await _tester.pumpWidget(
      UncontrolledProviderScope(
        container: _container,
        child: osmlApp(
          .dark,
          Consumer(
            builder: (_, ref, _) {
              _ref = ref;
              return SampleFrame(
                window: window,
                page: window == wideWindow ? albumOnWide : albumOnCompact,
                cover: sampleCover(),
              );
            },
          ),
        ),
      ),
    );
    await _tester.pumpAndSettle();
    openDeletionReview(shownRequest)(
      _tester.element(find.byKey(samplePageKey)),
      _ref,
    );
    await _tester.pumpAndSettle();
  }
}
