import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _pageTests();
  _sheetTests();
}

/// What a screen reader says for each button, in its order.
List<String> _spokenButtons(WidgetTester tester) => [
  for (final node in tester.semantics.simulatedAccessibilityTraversal())
    if (node.flagsCollection.isButton) node.label,
];

void _pageTests() {
  testWidgets('a screen reader hears which download each button of a row '
      'belongs to', (tester) async {
    await showDownloads(
      tester,
      downloadsState(
        active: approvedActive,
        queued: approvedQueued,
        finished: approvedFinished,
        damaged: twoDamaged,
      ),
      width: 390,
    );
    expect(
      _spokenButtons(tester),
      containsAllInOrder([
        'Re-download all',
        'Re-download Slow Light',
        'Delete file Slow Light',
        'Re-download Low Bridge',
        'Delete file Low Bridge',
        'Cancel Hollow Season',
        'Cancel Orchard Rain',
        'Cancel Still Shore',
        'Cancel Paper Hearts',
        'Cancel Open Signal',
        'Cancel Late Moon',
        'Clear',
        'Try again Winter Road',
      ]),
    );
  });
}

void _sheetTests() {
  testWidgets('a screen reader hears which changed download each button of the '
      'sheet belongs to', (tester) async {
    await showDownloads(
      tester,
      downloadsState(changed: approvedChanged.take(2).toList()),
      width: 390,
    );
    await tester.tap(buttonNamed('Review'));
    await tester.pumpAndSettle();
    expect(
      _spokenButtons(tester),
      containsAllInOrder([
        'Re-download Soft Moon',
        'Dismiss Soft Moon',
        'Re-download Second Sky',
        'Dismiss Second Sky',
      ]),
    );
  });
}
