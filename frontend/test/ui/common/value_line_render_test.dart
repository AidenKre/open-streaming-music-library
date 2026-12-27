import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/value_line.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/approved_places.dart';
import '../design/approved_screens.dart';
import '../design/print_piece.dart';
import 'approved_value_lines.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
}

void _approvedTests() {
  for (final page in approvedValues) {
    testApprovedPlaces<DrawnValue>(
      (theme) =>
          'the value lines of the ${page.name} page at 1280 stand where the '
          'approved ones do, $theme',
      page: 'value_lines_${page.name}',
      screen: wide,
      parts: page.lines,
      placeOf: (value) => atOwnHeight(value.at, value.line),
      expectAsApproved: _expectAsApproved,
      ground: page.ground,
      themes: approvedThemes(isApprovedInLight: page.isApprovedInLight),
    );
  }
}

void _expectAsApproved(WidgetTester tester, Finder shown, DrawnValue drawn) {
  final line = find.descendant(of: shown, matching: find.byType(ValueLine));
  final corner = tester.getTopLeft(line);
  final typed = [
    for (final (:text, :rect) in linesOf(tester, line))
      (text, rect.topLeft + corner),
  ];
  final ValueLine(:number, :label, :value) = drawn.line;
  for (final (words, left) in [
    (number == null ? label : '$number  $label', drawn.label),
    (value, drawn.value),
  ]) {
    expect(
      typed.where((part) => part.$1 == words).map((part) => part.$2),
      [
        offsetMoreOrLessEquals(
          Offset(left, drawn.at.top),
          epsilon: approvedLetterTolerance,
        ),
      ],
      reason: '"$words" among $typed',
    );
  }
  expect(typed, hasLength(2));
}

final _lines = [
  const ValueLine(label: 'Room left', value: '12 MB'),
  const ValueLine(
    label: 'Path',
    value: 'New Music/Mira Velde/Salt and Signal/03 Night Drive (Live).flac',
  ),
  const ValueLine(
    number: 3,
    label: 'Symphony No. 5 in C Minor, Op. 67, Live',
    value: '17 plays',
  ),
  const ValueLine(number: 1, label: 'Mira Velde', value: '78 plays'),
  ValueLine(number: 2, label: 'Halcyon Pier', value: '20 plays', onTap: () {}),
];

void _stateTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('short, long and numbered value lines, and one with the '
        'keyboard on it, fit at both text sizes, $theme', (tester) async {
      await captureRenders(
        tester,
        page: 'value_lines_states',
        state: theme,
        widths: [compact.width],
        textScales: const [1, 1.3],
        builder: (_) => osmlApp(
          tokens,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: _lines,
            ),
          ),
        ),
        beforeCapture: (tester) async {
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();

          expect(tester.takeException(), isNull);
          for (final (index, line) in _lines.indexed) {
            expectLinesFit(
              tester,
              find.byType(ValueLine).at(index),
              name: line.label,
            );
          }
        },
      );
    });
  }
}
