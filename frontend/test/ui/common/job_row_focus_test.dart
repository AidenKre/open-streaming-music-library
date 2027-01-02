import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';

void main() {
  _goneButtonTests();
}

/// Shows a row with the buttons [labels], which record their presses in
/// [presses].
Future<void> _show(
  WidgetTester tester,
  List<String> labels,
  List<String> presses,
) async {
  await tester.pumpWidget(
    osmlApp(
      .dark,
      Align(
        alignment: Alignment.topLeft,
        child: JobRow(
          title: 'Slow Light',
          buttons: [
            for (final label in labels)
              Button(label: label, size: .low, onTap: () => presses.add(label)),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
}

void _goneButtonTests() {
  testWidgets('when a button of a row goes, the focus stays on the other '
      'button if it was there, and does not come to it otherwise', (
    tester,
  ) async {
    for (final (tabs, pressed) in [
      (1, ['Re-download']),
      (2, ['Delete file', 'Delete file']),
    ]) {
      await tester.pumpWidget(const SizedBox.shrink());
      final presses = <String>[];
      await _show(tester, ['Re-download', 'Delete file'], presses);
      for (var i = 0; i < tabs; i++) {
        await pressKey(tester, LogicalKeyboardKey.tab);
      }
      await pressKey(tester, LogicalKeyboardKey.enter);

      await _show(tester, ['Delete file'], presses);
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(presses, pressed);
    }
  });
}
