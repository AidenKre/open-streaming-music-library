import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/panel_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
  _stateTests();
}

/// The name of the menu on the screen, or what is said of the tracks that play.
String _shown(WidgetTester tester) => find.byType(Sheet).evaluate().isNotEmpty
    ? 'the menu of ${spokenOnOpening()}'
    : spokenLabels(
        tester,
      ).where((label) => label.contains('Playing')).join('; ');

/// The first text on the screen that has what [pattern] says.
String _textWith(WidgetTester tester, String pattern) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? '')
    .firstWhere(RegExp(pattern).hasMatch, orElse: () => 'nothing');

void _stateTests() {
  testWidgets('the scripted run of select mode selects three tracks and plays '
      'them next', (tester) async {
    final shots = await shotsOfRun(
      tester,
      'album_select',
      () => _textWith(tester, r'\d selected| next\.$'),
    );
    expect(shots, ['0 selected', '3 selected', '3 tracks play next.']);
  });

  testWidgets('the scripted run of the downloads shows a part, the question, '
      'none and all', (tester) async {
    final shots = await shotsOfRun(
      tester,
      'album_downloads',
      () => find.byType(Dialog).evaluate().isNotEmpty
          ? '${spokenOnOpening()}'
          : _textWith(tester, r'^\d+ of 11|^Saved$'),
    );
    expect(shots, [
      '4 of 11',
      'Delete 4 downloads?',
      '0 of 11 on this device',
      'Saved',
    ]);
  });

  testWidgets('the scripted run offline shows what is on the device and '
      'selects a track', (tester) async {
    final shots = await shotsOfRun(
      tester,
      'album_offline',
      () => _textWith(tester, r'\d selected|^4 of 11'),
    );
    expect(shots, ['4 of 11', '1 selected']);
  });
}

void _runTests() {
  testWidgets('the scripted run opens the menu of a track and starts another '
      'one', (tester) async {
    final shown = await shotsOfRun(tester, 'album_row', () => _shown(tester));
    expect(shown, [
      '2, Night Drive, 4:12, Playing',
      'the menu of Soft Moon',
      '1, Salt Line, 3:21, Playing',
    ]);
  });
}
