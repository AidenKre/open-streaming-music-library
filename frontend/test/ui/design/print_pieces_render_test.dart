import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'print_piece.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

const _longTitle =
    'The Extraordinarily Long Title That Keeps Going Past Every Reasonable '
    'Edge (Live at Somewhere, Remastered)';

typedef _Title = ({
  String state,
  Size screen,
  Display title,

  /// Where its box stands on the approved page.
  Rect place,

  /// How wide the letters of each line are.
  List<(String, double)> lines,
});

/// Titles of the approved pages, each where it stands there. The width of a
/// line is that of its letters in the step of the title, without the offset of
/// the second print. The drawing has the same width where it uses that size.
const _titles = <_Title>[
  (
    state: 'section',
    screen: _phone,
    title: Display('Recently played', step: .headingCompact),
    place: Rect.fromLTWH(18, 460.1, 270, 40),
    lines: [('RECENTLY PLAYED', 119.9)],
  ),
  (
    state: 'section',
    screen: _desktop,
    title: Display('Recently played', step: .heading),
    place: Rect.fromLTWH(64, 400.7, 600, 40),
    lines: [('RECENTLY PLAYED', 146.5)],
  ),
  (
    state: 'album',
    screen: _phone,
    title: Display('Salt and Signal', step: .displaySmall),
    place: Rect.fromLTWH(18, 447.8, 354, 40),
    lines: [('SALT AND SIGNAL', 186.5)],
  ),
  (
    state: 'album',
    screen: _desktop,
    title: Display('Salt and Signal', step: .displayLarge),
    place: Rect.fromLTWH(470, 118.2, 740, 80),
    lines: [('SALT AND SIGNAL', 359.6)],
  ),
  (
    state: 'library',
    screen: _phone,
    title: Display('Library', step: .displayCompact),
    place: Rect.fromLTWH(18, 15.4, 354, 50),
    lines: [('LIBRARY', 99.5)],
  ),
  (
    state: 'library',
    screen: _desktop,
    title: Display('Library', step: .display),
    place: Rect.fromLTWH(40, 68.8, 700, 60),
    lines: [('LIBRARY', 118.1)],
  ),
  (
    state: 'player',
    screen: _phone,
    title: Display('Night Drive', step: .display),
    place: Rect.fromLTWH(102, 275.5, 270, 60),
    lines: [('NIGHT DRIVE', 185.6)],
  ),
  (
    state: 'player',
    screen: _desktop,
    title: Display('Night Drive', step: .displayPlayer),
    place: Rect.fromLTWH(540, 119.5, 680, 90),
    lines: [('NIGHT DRIVE', 302.8)],
  ),
  (
    state: 'wrapped',
    screen: _phone,
    title: Display('Night Drive', step: .display),
    place: Rect.fromLTWH(196, 138.8, 176, 100),
    lines: [('NIGHT', 84.4), ('DRIVE', 84.4)],
  ),
  (
    state: 'home_docked',
    screen: _desktop,
    title: Display('Night Drive', step: .displayLarge),
    place: Rect.fromLTWH(352, 117.5, 420, 80),
    lines: [('NIGHT DRIVE', 263.7)],
  ),
  (
    state: 'album_docked',
    screen: _desktop,
    title: Display('Salt and Signal', step: .displayLarge),
    place: Rect.fromLTWH(334, 118.2, 540, 80),
    lines: [('SALT AND SIGNAL', 359.6)],
  ),
  (
    state: 'dialog',
    screen: _phone,
    title: Display(
      'Set stream quality to 256 kbps?',
      step: .displaySmall,
      textAlign: .center,
    ),
    place: Rect.fromLTWH(110, 203, 170, 100),
    lines: [('SET STREAM', 124.3), ('QUALITY TO', 124.3), ('256 KBPS?', 111.9)],
  ),
  (
    state: 'cut',
    screen: _phone,
    title: Display(_longTitle, step: .displaySmall, maxLines: 3),
    place: Rect.fromLTWH(196, 138.1, 188, 110),
    lines: [('THE', 37.3), ('EXTRAORDINARILY', 186.5), ('LONG TITLE…', 136.8)],
  ),
  (
    state: 'cut',
    screen: _desktop,
    title: Display(_longTitle, step: .display, maxLines: 1),
    place: Rect.fromLTWH(290, 118.8, 712, 60),
    lines: [
      (
        'THE EXTRAORDINARILY LONG '
            'TITLE THAT KEEPS…',
        708.6,
      ),
    ],
  ),
  (
    state: 'error',
    screen: _phone,
    title: Display('!', step: .displayPlayer, error: true),
    place: Rect.fromLTWH(40, 154.9, 60, 90),
    lines: [('!', 27.5)],
  ),
];

/// [child] on the ground of [tokens].
Widget _onGround(OsmlTokens tokens, Widget child) => OsmlTheme(
  tokens: tokens,
  child: ColoredBox(color: tokens.color(.background), child: child),
);

void main() {
  setUpAll(loadAppFonts);

  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    _titleTests(theme, tokens);
    _tapeTests(theme, tokens);
    _sheetTests(theme, tokens);
  }
  _slipTests();
}

void _titleTests(String theme, OsmlTokens tokens) {
  for (final (:state, :screen, :title, :place, :lines) in _titles) {
    testWidgets(
      'the lines of the $state title at ${screen.width.toInt()} have the '
      'width of their step, in the $theme theme',
      (tester) async {
        await captureRenders(
          tester,
          page: 'display_$theme',
          state: state,
          widths: [screen.width],
          height: screen.height,
          builder: (context) => _onGround(
            tokens,
            Stack(
              children: [
                Positioned.fromRect(
                  rect: place,
                  child: Align(alignment: Alignment.topLeft, child: title),
                ),
              ],
            ),
          ),
        );

        final shown = linesOf(tester, find.byType(Display));
        expect(
          [for (final line in shown) line.text],
          [for (final (text, _) in lines) text],
        );
        for (final (i, (text, width)) in lines.indexed) {
          expect(shown[i].rect.width, closeTo(width, 0.2), reason: text);
        }
      },
    );
  }
}

/// A cover of Home, a dialog, the card with the server's address, the queue and
/// the menu of a track, each where it stands on the approved page, as plain
/// areas.
final _taped = [
  (
    state: 'cover',
    tape: (Widget child) => Tape.onCover(child: child),
    screen: _phone,
    place: const Rect.fromLTWH(26, 146, 136, 136),
    degrees: -1.8,
  ),
  (
    state: 'cover',
    tape: (Widget child) => Tape.onCover(child: child),
    screen: _desktop,
    place: const Rect.fromLTWH(64, 100, 236, 236),
    degrees: -1.4,
  ),
  (
    state: 'sheet',
    tape: (Widget child) => Tape.onSheet(child: child),
    screen: _phone,
    place: const Rect.fromLTWH(16, 172, 342, 480),
    degrees: 0.0,
  ),
  (
    state: 'sheet',
    tape: (Widget child) => Tape.onSheet(child: child),
    screen: _desktop,
    place: const Rect.fromLTWH(430, 143, 420, 494),
    degrees: 0.0,
  ),
  (
    state: 'sheet_top',
    tape: (Widget child) => Tape.onSheetTop(child: child),
    screen: _phone,
    place: const Rect.fromLTWH(12, 222, 366, 606),
    degrees: 0.0,
  ),
  (
    state: 'sheet_top',
    tape: (Widget child) => Tape.onSheetTop(child: child),
    screen: _desktop,
    place: const Rect.fromLTWH(640, 110, 540, 560),
    degrees: 0.0,
  ),
  (
    state: 'bottom_sheet',
    tape: (Widget child) => Tape.onBottomSheet(child: child),
    screen: _phone,
    place: const Rect.fromLTWH(6, 92, 378, 700),
    degrees: 0.0,
  ),
  (
    state: 'bottom_menu',
    tape: (Widget child) => Tape.onBottomMenu(child: child),
    screen: _phone,
    place: const Rect.fromLTWH(6, 328, 378, 458),
    degrees: 0.0,
  ),
];

void _tapeTests(String theme, OsmlTokens tokens) {
  for (final (:state, :tape, :screen, :place, :degrees) in _taped) {
    testWidgets(
      'tape holds the $state at ${screen.width.toInt()} without moving it, '
      'in the $theme theme',
      (tester) async {
        final paper = ColoredBox(
          color: tokens.color(.panelAlt),
          child: const SizedBox.expand(),
        );
        await captureRenders(
          tester,
          page: 'tape_$theme',
          state: state,
          widths: [screen.width],
          height: screen.height,
          builder: (context) => _onGround(
            tokens,
            Stack(
              children: [
                Positioned.fromRect(
                  rect: place,
                  child: RotationTransition(
                    turns: AlwaysStoppedAnimation(degrees / 360),
                    child: tape(paper),
                  ),
                ),
              ],
            ),
          ),
        );

        expect(tester.getSize(find.byWidget(paper)), place.size);
      },
    );
  }
}

void _sheetTests(String theme, OsmlTokens tokens) {
  testWidgets('every step, a cut title, an error and the mark fit a phone with '
      'larger text, in the $theme theme', (tester) async {
    await captureRenders(
      tester,
      page: 'print_pieces_$theme',
      state: 'all',
      widths: [_phone.width],
      textScales: const [1, 1.3],
      builder: (context) => _onGround(
        tokens,
        Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              const AppMark(lettering: 'aiden music', label: 'Aiden Music'),
              for (final step in OsmlType.values)
                if (step.typeface == .headline)
                  Display('Night Drive', step: step),
              const Display(_longTitle, step: .displaySmall, maxLines: 2),
              const Display('Not synced yet', step: .display, error: true),
            ],
          ),
        ),
      ),
      beforeCapture: (tester) async {
        final screen = Offset.zero & _phone;
        for (final title in find.byType(Display).evaluate()) {
          final box = tester.getRect(find.byWidget(title.widget));
          expect(screen.expandToInclude(box), screen);
        }
      },
    );

    expect(tester.takeException(), isNull);
  });
}

void _slipTests() {
  for (final (screen, step, place) in const [
    (_phone, OsmlType.display, Rect.fromLTWH(196, 138.8, 176, 100)),
    (_desktop, OsmlType.displayLarge, Rect.fromLTWH(352, 117.5, 420, 80)),
  ]) {
    testWidgets(
      'the title of the playing track at ${screen.width.toInt()} slips as its '
      'host says and never by itself',
      (tester) async {
        for (final (name, milliseconds) in [
          ('t00', 0),
          ('t13', 1300),
          ('t26', 2600),
          ('t39', 3900),
        ]) {
          await captureRenders(
            tester,
            page: 'display_dark',
            state: 'playing_$name',
            widths: [screen.width],
            height: screen.height,
            builder: (context) => _onGround(
              OsmlTokens.dark,
              Stack(
                children: [
                  Positioned.fromRect(
                    rect: place,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Display(
                        'Night Drive',
                        step: step,
                        slip: .at(Duration(milliseconds: milliseconds)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            beforeCapture: (tester) async {
              await tester.pump(Duration(milliseconds: milliseconds));
              expect(tester.binding.hasScheduledFrame, isFalse);
            },
          );
        }
      },
    );
  }
}
