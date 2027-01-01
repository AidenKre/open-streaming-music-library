import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/common/sync_line.dart';

import '../../helpers/app_fonts.dart';
import '../design/print_piece.dart';
import 'page_state_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _syncLineTests();
}

const _refusal =
    'The library on the server is damaged and cannot be read. Restore it from '
    'a backup.';

/// Every line that a sync leaves when it ends, whether it says that something
/// failed, and the button its value names.
const _lines = <(SyncLine, bool, String?)>[
  (NoSyncLine(), false, null),
  (SyncFailedLine(), true, 'Try again'),
  (SyncRefusedLine(_refusal), true, null),
  (ServerRestoredLine(), true, 'Settings'),
  (ListensRestoredLine(), true, 'Settings'),
];

final _view = find.byType(SyncLineView);

Future<void> _pump(
  WidgetTester tester,
  SyncLine line, {
  List<String>? reports,
  double textScale = 1,
}) => pumpPiece(
  tester,
  SyncLineView(
    line: line,
    onTryAgain: () async => reports!.add('Try again'),
    onOpenSettings: () => reports!.add('Settings'),
  ),
  width: 354,
  textScale: textScale,
);

String _textOf(WidgetTester tester) =>
    linesOf(tester, _view).map((line) => line.text).join(' ');

void _syncLineTests() {
  testWidgets('each line about the sync has the button its value names and no '
      'other, reports each press on it once, and looks failed only where '
      'something has', (tester) async {
    for (final (line, hasFailed, button) in _lines) {
      final reports = <String>[];
      await _pump(tester, line, reports: reports);
      expect(buttonLabels(tester), [?button], reason: '${line.runtimeType}');
      if (line.message case final message?) {
        await expectStatusLook(tester, message, hasFailed: hasFailed);
      }
      if (button == null) continue;

      await pressButton(tester, button);
      expect(reports, [button]);
      await pressButton(tester, button);
      expect(reports, [button, button]);
    }
  });

  testWidgets('a line about the sync says its whole message, in as many lines '
      'as that takes at both text sizes', (tester) async {
    for (final textScale in [1.0, 1.3]) {
      for (final (line, _, _) in _lines) {
        await _pump(tester, line, textScale: textScale);

        expect(tester.takeException(), isNull);
        _expectWhole(tester, line.message, '${line.runtimeType} at $textScale');
      }
    }
  });
}

/// The view shows all of [message], and is not there without one.
void _expectWhole(WidgetTester tester, String? message, String reason) {
  final size = tester.getSize(_view);
  if (message == null) {
    expect(_textOf(tester), isEmpty, reason: reason);
    expect(size.height, 0, reason: reason);
    return;
  }
  expect(_textOf(tester), contains(message), reason: reason);
  expect(size.width, 354, reason: reason);
  for (final (:text, :rect) in linesOf(tester, _view)) {
    expect(rect.right, lessThanOrEqualTo(354.1), reason: text);
    expect(rect.bottom, lessThanOrEqualTo(size.height + 0.1), reason: text);
  }
}
