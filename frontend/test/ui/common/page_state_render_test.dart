import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/smudge.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/page_samples.dart';
import '../design/page_stage.dart';
import '../design/print_piece.dart';
import '../design/sample_pictures.dart';
import 'approved_page_states.dart';
import 'page_state_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

/// When a picture is taken, by the end of its name.
const _once = {'': Duration.zero};
const _times = {
  '_t00': Duration.zero,
  '_t13': Duration(milliseconds: 1300),
  '_t26': Duration(milliseconds: 2600),
  '_t39': Duration(milliseconds: 3900),
};

void _renderTests() {
  for (final scene in stateScenes) {
    final name = scene.name.replaceAll('_', ' ');
    for (final theme in osmlThemes.keys) {
      testWidgets(
        '$name: fits its window at both text sizes, and stands where '
        'an approved page has it, $theme',
        (tester) => _drawAll(tester, scene, theme),
      );
    }
  }
}

Future<void> _drawAll(
  WidgetTester tester,
  StateScene scene,
  String theme,
) async {
  for (final window in [compactWindow, if (scene.hasWide) wideWindow]) {
    for (final textScale in [1.0, 1.3]) {
      await _draw(tester, scene, theme, window, textScale);
    }
  }
}

Future<void> _draw(
  WidgetTester tester,
  StateScene scene,
  String theme,
  Size window,
  double textScale,
) async {
  final isWide = window == wideWindow;
  final cover = sampleCover();
  final times = scene.moves && textScale == 1 ? _times : _once;
  for (final MapEntry(key: ending, value: time) in times.entries) {
    await captureRenders(
      tester,
      page: 'state_${scene.name}',
      state: '$theme$ending',
      widths: [window.width],
      height: window.height,
      textScales: [textScale],
      builder: (_) => osmlApp(
        osmlThemes[theme]!,
        OsmlMotion(
          allowed: scene.allowsMotion,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: scene.isNarrow ? 320 : window.width,
              child: SampleApp(
                cover: cover,
                spec: _spec(scene, isWide: isWide),
              ),
            ),
          ),
        ),
      ),
      beforeCapture: (tester) async {
        await tester.pump();
        if (scene.hasFocus) {
          // On compact the settings have the focus before the card.
          final tabs = isWide ? 1 : 2;
          for (var tab = 0; tab < tabs; tab++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          }
          await tester.pump();
          await tester.pump(const Duration(seconds: 5));
        }
        await tester.pump(time);
        expect(tester.takeException(), isNull);
        _expectInWindow(tester, window, scrolls: scene.hasFocus);
        if (!scene.allowsMotion) {
          final words = linesOf(tester, pageFinder).map((line) => line.text);
          expect(words.join(' '), contains(longErrorTitle));
        }
        if (textScale == 1) {
          _expectAsDrawn(tester, isWide ? scene.onWide : scene.onCompact);
        }
      },
    );
  }
}

/// The page of the approved drawings, whose first line is that of Home. A
/// narrow one has no room for the settings.
PageSpec _spec(StateScene scene, {required bool isWide}) => PageSpec(
  leading: const AppMark(lettering: 'aiden music', label: 'Aiden Music'),
  headerButtons: [
    if (!isWide && !scene.isNarrow)
      Button(label: 'Settings', kind: .quiet, sign: .settings, onTap: () {}),
  ],
  body: scene.body(isWide: isWide),
);

/// All words and buttons of the page are whole between the sides of the
/// window. The words of a title that [scrolls] are not.
void _expectInWindow(
  WidgetTester tester,
  Size window, {
  required bool scrolls,
}) {
  final parts = [
    for (var i = 0; i < buttonsFinder.evaluate().length; i++)
      tester.getRect(buttonsFinder.at(i)),
    if (!scrolls)
      for (final line in linesOf(tester, find.byType(SampleApp))) line.rect,
  ];
  expect(parts, isNotEmpty);
  for (final part in parts) {
    expect(part.left, greaterThanOrEqualTo(0));
    expect(part.right, lessThanOrEqualTo(window.width));
  }
}

/// Within 3 pixels of the drawing.
Matcher _near(double value) => closeTo(value, 3);

void _expectAsDrawn(WidgetTester tester, DrawnState drawn) {
  final lines = linesOf(tester, find.byType(SampleApp));
  for (final (:text, :left, :right, :middle) in drawn.texts) {
    final at = lines.singleWhere((line) => line.text == text).rect;
    if (left != null) expect(at.left, _near(left), reason: text);
    if (right != null) expect(at.right, _near(right), reason: text);
    if (middle != null) expect(at.center.dy, _near(middle), reason: text);
  }
  for (final (:label, :left, :width, :middle) in drawn.buttons) {
    final at = tester.getRect(buttonCalled(label));
    expect(at.left, _near(left), reason: label);
    expect(at.width, _near(width), reason: label);
    if (middle != null) expect(at.center.dy, _near(middle), reason: label);
  }
  if (drawn.line case (:final left, :final right, :final middle)) {
    final at = tester.getRect(find.byType(ProgressBar));
    expect(at.left, _near(left));
    expect(at.right, _near(right));
    expect(at.center.dy, _near(middle));
  }
  _expectShimmer(tester, find.byType(CoverShimmer), drawn.covers);
  _expectShimmer(tester, find.byType(RowShimmer), drawn.rows);
  _expectSmudges(tester, drawn.smudges);
}

/// The places in [found] have the [sides] of the drawing, if that has any.
void _expectShimmer(
  WidgetTester tester,
  Finder found,
  List<(double, double)> sides,
) {
  if (sides.isEmpty) return;
  expect(found, findsNWidgets(sides.length));
  for (final (index, (left, right)) in sides.indexed) {
    final at = tester.getRect(found.at(index));
    expect(at.left, _near(left), reason: 'place $index');
    expect(at.right, _near(right), reason: 'place $index');
  }
}

void _expectSmudges(WidgetTester tester, List<DrawnSmudge> drawn) {
  if (drawn.isEmpty) return;
  final found = find.byType(Smudge);
  expect(found, findsNWidgets(drawn.length));
  final smudges = [
    for (var i = 0; i < drawn.length; i++)
      (tester.widget<Smudge>(found.at(i)), tester.getRect(found.at(i))),
  ]..sort((a, b) => a.$2.center.dx.compareTo(b.$2.center.dx));
  for (final (index, (:strokes, :middle, :size)) in drawn.indexed) {
    final (smudge, at) = smudges[index];
    expect(smudge.strokes, strokes);
    expect((at.center - middle).distance, lessThan(12), reason: '$middle');
    expect(at.size.shortestSide, closeTo(size, 12), reason: '$middle');
  }
}
