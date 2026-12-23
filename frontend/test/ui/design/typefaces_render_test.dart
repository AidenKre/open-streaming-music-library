import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/render_capture.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// The headlines of the approved pages: the top left corner of each, and how
/// wide its letters are, without the offset of the second print.
const _headlines = [
  (
    page: 'home',
    size: _compact,
    step: OsmlType.headingCompact,
    words: 'RECENTLY PLAYED',
    at: Offset(18, 460.1),
    width: 119.9,
  ),
  (
    page: 'home',
    size: _wide,
    step: OsmlType.heading,
    words: 'RECENTLY PLAYED',
    at: Offset(64, 400.7),
    width: 146.5,
  ),
  (
    page: 'album',
    size: _compact,
    step: OsmlType.displaySmall,
    words: 'SALT AND SIGNAL',
    at: Offset(18, 447.8),
    width: 186.5,
  ),
  (
    page: 'album',
    size: _wide,
    step: OsmlType.displayLarge,
    words: 'SALT AND SIGNAL',
    at: Offset(470, 118.2),
    width: 359.6,
  ),
  (
    page: 'albums',
    size: _compact,
    step: OsmlType.displayCompact,
    words: 'LIBRARY',
    at: Offset(18, 15.4),
    width: 99.5,
  ),
  (
    page: 'albums',
    size: _wide,
    step: OsmlType.display,
    words: 'LIBRARY',
    at: Offset(40, 68.8),
    width: 118.1,
  ),
  (
    page: 'player',
    size: _compact,
    step: OsmlType.display,
    words: 'NIGHT DRIVE',
    at: Offset(102, 275.5),
    width: 185.6,
  ),
  (
    page: 'player',
    size: _wide,
    step: OsmlType.displayPlayer,
    words: 'NIGHT DRIVE',
    at: Offset(540, 119.5),
    width: 302.8,
  ),
];

/// [child] on the ground of the dark theme.
Widget _onDark(Widget Function(OsmlTokens osml) child) => OsmlTheme(
  tokens: OsmlTokens.dark,
  child: Builder(
    builder: (context) => ColoredBox(
      color: context.osml.color(.background),
      child: child(context.osml),
    ),
  ),
);

void main() {
  setUpAll(loadAppFonts);

  _headlineTests();
  _weightTests();
}

void _headlineTests() {
  for (final (:page, :size, :step, :words, :at, :width) in _headlines) {
    testWidgets('the headline of the $page page at ${size.width} is set in '
        '${step.name}', (tester) async {
      await captureRenders(
        tester,
        page: 'typefaces',
        state: page,
        widths: [size.width],
        height: size.height,
        builder: (context) => _onDark(
          (osml) => Stack(
            children: [
              Positioned(
                left: at.dx,
                top: at.dy,
                child: Transform.scale(
                  scaleX: osml.horizontalScale(step),
                  scaleY: 1,
                  alignment: Alignment.topLeft,
                  child: Text(
                    words,
                    style: osml.type(step).copyWith(color: osml.color(.text)),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      expect(tester.getRect(find.text(words)).width, closeTo(width, 0.1));
    });
  }
}

void _weightTests() {
  testWidgets('bold letters beside regular ones of the same size are as wide '
      'as they are', (tester) async {
    await captureRenders(
      tester,
      page: 'typefaces',
      state: 'weights',
      widths: const [390],
      builder: (context) => _onDark((osml) {
        final ink = osml.color(.text);
        final regular = osml.type(.body).copyWith(color: ink, fontSize: 24);
        final bold = osml.type(.title).copyWith(color: ink, fontSize: 24);
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Text('Regular √', style: regular),
            Text('Bold √ 12', style: bold),
          ],
        );
      }),
    );

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text('Regular √')).width, closeTo(136.5, 0.1));
    expect(tester.getSize(find.text('Bold √ 12')).width, closeTo(136.5, 0.1));
  });
}
