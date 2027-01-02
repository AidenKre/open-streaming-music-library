import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import '../../../ui/design/approved_places.dart' show approvedLetterTolerance;
import '../../../ui/design/print_piece.dart' show linesOf;
import 'volume_stage.dart';

/// The volume control beside the buttons of the player, at the places that the
/// approved pages have it.
void main() {
  setUpAll(loadAppFonts);

  _closedTests();
  _openTests();
  _draggedTests();
}

typedef _Approved = ({
  double width,
  double height,
  Offset sign,
  Rect strip,
  Rect line,
  Offset percent,
  Offset minus,
  Offset plus,
});

const _sizes = <_Approved>[
  (
    width: phoneWidth,
    height: 844,
    sign: Offset(341, 520),
    strip: Rect.fromLTWH(12, 566, 353, 40),
    line: Rect.fromLTWH(86, 571, 245, 30),
    percent: Offset(24, 576),
    minus: Offset(70.5, 585),
    plus: Offset(345.5, 585),
  ),
  (
    width: wideWidth,
    height: 800,
    sign: Offset(1194, 334),
    strip: Rect.fromLTWH(928, 378, 292, 44),
    line: Rect.fromLTWH(1002, 385, 184, 30),
    percent: Offset(940, 390),
    minus: Offset(986.5, 399),
    plus: Offset(1200.5, 399),
  ),
];

/// How far a part may be from its approved place.
const _tolerance = 1.5;

Future<void> _draw(
  WidgetTester tester,
  _Approved size, {
  required String state,
  required double volume,
  String theme = 'dark',
  required Future<void> Function() act,
}) => captureRenders(
  tester,
  page: 'volume',
  state: state,
  widths: [size.width],
  height: size.height,
  builder: (_) => ProviderScope(
    overrides: VolumePlayer(volume).overrides,
    child: osmlApp(osmlThemes[theme]!, const VolumePlace()),
  ),
  beforeCapture: (tester) async {
    await act();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      tester.getCenter(volumeSign),
      offsetMoreOrLessEquals(size.sign, epsilon: _tolerance),
    );
  },
);

void _closedTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the closed volume control is the speaker sign at the end of '
        'the controls, in the $theme theme', (tester) async {
      for (final size in _sizes) {
        await _draw(
          tester,
          size,
          state: 'closed_$theme',
          volume: 0.7,
          theme: theme,
          act: () async => expect(volumeStrip, findsNothing),
        );
      }
    });
  }
}

void _expectStrip(WidgetTester tester, _Approved size, String percent) {
  Matcher near(Rect place) => rectMoreOrLessEquals(place, epsilon: _tolerance);
  expect(tester.getRect(volumeStrip), near(size.strip));
  final line = tester.getRect(find.byType(Slider));
  expect(line.left, closeTo(size.line.left, _tolerance));
  expect(line.right, closeTo(size.line.right, _tolerance));
  expect(line.center.dy, closeTo(size.line.center.dy, _tolerance));

  final texts = {
    for (final (:text, :rect) in linesOf(tester, volumeStrip))
      text: rect.shift(tester.getTopLeft(volumeStrip)),
  };
  expect(texts.keys, unorderedEquals([percent, '-', '+']));
  for (final (place, approved) in [
    (texts[percent]!.topLeft, size.percent),
    (texts['-']!.center, size.minus),
    (texts['+']!.center, size.plus),
  ]) {
    expect(
      place,
      offsetMoreOrLessEquals(approved, epsilon: approvedLetterTolerance),
    );
  }
}

void _openTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the open strip stands where the approved pages have it, '
        'whatever the volume, in the $theme theme', (tester) async {
      for (final size in _sizes) {
        for (final percent in [0, 40, 70, 100]) {
          await _draw(
            tester,
            size,
            state: 'open_${percent}_$theme',
            volume: percent / 100,
            theme: theme,
            act: () => tester.tap(volumeSign),
          );
          _expectStrip(tester, size, '$percent%');
        }
      }
    });
  }
}

void _draggedTests() {
  testWidgets('a dragged volume has the percent of where the finger is', (
    tester,
  ) async {
    for (final size in _sizes) {
      await _draw(
        tester,
        size,
        state: 'dragged',
        volume: 0.4,
        act: () async {
          await tester.tap(volumeSign);
          await tester.pump();
          final line = tester.getRect(find.byType(Slider));
          Offset at(double part) => line.centerLeft + Offset(part, 0);
          final finger = await tester.startGesture(at(0.4 * line.width));
          addTearDown(finger.up);
          await finger.moveTo(at(0.5 * line.width));
          await tester.pump();
          await finger.moveTo(at(0.55 * line.width));
        },
      );
      _expectStrip(tester, size, '55%');
    }
  });
}
