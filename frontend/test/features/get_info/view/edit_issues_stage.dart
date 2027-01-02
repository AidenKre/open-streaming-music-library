import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../../helpers/osml_app.dart';
import '../../../helpers/reduced_motion.dart';
import '../../../helpers/test_container.dart';
import '../../../ui/design/covered_page_sample.dart';
import '../../../ui/design/panel_stage.dart' show compactWindow, wideWindow;
import '../../../ui/design/sample_pictures.dart' show sampleCover;
import '../fake_edit_issues_commands.dart';

/// The state and the commands of the sheet.
List<Override> issuesFakes(
  FakeEditIssuesCommands commands,
  EditIssuesState Function(Ref ref) state,
) => [
  editIssuesStateProvider.overrideWithBuild((ref, _) => state(ref)),
  editIssuesCommandsProvider.overrideWithValue(commands),
];

/// An app with a page, over which [openEditIssues] opens the sheet. The test
/// says what its state is.
class EditIssuesStage {
  factory EditIssuesStage(WidgetTester tester, EditIssuesState first) {
    final commands = FakeEditIssuesCommands();
    final state = testValue(first);
    final container = testContainer(
      overrides: issuesFakes(commands, (ref) => ref.watch(state)),
    );
    return EditIssuesStage._(tester, container, commands, state);
  }

  EditIssuesStage._(this._tester, this._container, this.commands, this._state);

  final WidgetTester _tester;
  final ProviderContainer _container;
  final FakeEditIssuesCommands commands;
  final NotifierProvider<TestValue<EditIssuesState>, EditIssuesState> _state;
  late WidgetRef _ref;

  Future<void> show(EditIssuesState state) async {
    _container.read(_state.notifier).set(state);
    await _tester.pumpAndSettle();
  }

  bool get isShown => find.byType(Sheet).evaluate().isNotEmpty;

  /// Shows the page and opens the sheet from it.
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
    openEditIssues(_tester.element(find.byKey(samplePageKey)), _ref);
    await _tester.pumpAndSettle();
  }
}
