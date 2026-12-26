import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/activity/activity_item.dart';

import 'app_root_stage.dart';

void main() {
  _behindPanelTests();
  _nextSessionTests();
}

ActivityItem _upload(ActivitySeverity severity) => ActivityItem(
  id: 'upload',
  kind: ActivityKind.upload,
  severity: severity,
  title: 'Sending 3 files',
  endedTitle: 'Upload ended',
  isWork: true,
);

/// An upload that starts, fails and is no longer reported.
Future<void> _failUpload(RootStage stage) async {
  for (final items in [
    [_upload(.info)],
    [_upload(.error)],
    <ActivityItem>[],
  ]) {
    stage.report(items);
    await stage.settle();
  }
}

/// What the bell reads as it is drawn: the title of each row, and whether it is
/// over.
List<(String, bool)> _rowsOf(RootStage stage) => [
  for (final row in stage.container.read(notificationsStateProvider).rows)
    (row.title, row.isOver),
];

void _behindPanelTests() {
  for (final (what, open) in <(String, Future<void> Function(RootStage))>[
    ('a panel of the frame', (stage) => stage.openPanel()),
    ('a page above the frame', (stage) => stage.openSessionPage()),
  ]) {
    testWidgets('work that starts and fails behind $what stands in the bell '
        'as over', (tester) async {
      final stage = RootStage(tester)..frame = 'north';
      await stage.show();
      // The bell itself is on the page.
      expect(find.byType(BellReader), findsOneWidget);
      await open(stage);

      await _failUpload(stage);

      expect(_rowsOf(stage), [('Upload ended', true)]);
    });
  }
}

void _nextSessionTests() {
  testWidgets('what ended stays when another frame takes the place of the '
      'one before, and is gone after the frame has gone', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    await _failUpload(stage);

    stage.frame = 'south';
    await stage.settle();
    expect(_rowsOf(stage), [('Upload ended', true)]);

    stage.frame = null;
    await stage.settle();
    stage.frame = 'north';
    await stage.settle();
    expect(_rowsOf(stage), isEmpty);

    // The feed hears of everything for this frame too.
    await stage.openPanel();
    await _failUpload(stage);
    expect(_rowsOf(stage), [('Upload ended', true)]);
  });
}
