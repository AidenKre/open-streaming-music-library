import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/edit_issues_sheet.dart';

import '../../../helpers/page_smoke.dart';
import '../fake_edit_issues_commands.dart';
import 'edit_issues_samples.dart';
import 'edit_issues_stage.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  testWidgets(
    'the edit issues hold in each state, at every width and size of text',
    (tester) => smokePage<EditIssuesState>(
      tester,
      page: const Align(child: EditIssuesSheet()),
      states: issueSamples,
      statusOf: (state) => state.status,
      overridesFor: (state) =>
          issuesFakes(FakeEditIssuesCommands(), (_) => state),
    ),
  );
}
