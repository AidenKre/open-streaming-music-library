import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'print_piece.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

void _ignore() {}

void main() {
  setUpAll(loadAppFonts);

  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    _partTests(theme, tokens);
    _sectionTests(theme, tokens);
    _sheetOfAllTests(theme, tokens);
  }
}

/// A page of [tokens] with [part] at [place].
Widget _pageWith(OsmlTokens tokens, Rect place, Widget part) => OsmlTheme(
  tokens: tokens,
  child: ColoredBox(
    color: tokens.color(.background),
    child: OsmlLayoutBuilder(
      builder: (_, _) => Stack(
        children: [Positioned.fromRect(rect: place, child: part)],
      ),
    ),
  ),
);

/// A text that stands in the middle of a box, as the lettering of a button.
class _Label extends StatelessWidget {
  const _Label(this.text, {this.color = OsmlColor.text});

  final String text;
  final OsmlColor color;

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      text,
      style: context.osml
          .type(.detail)
          .copyWith(color: context.osml.color(color)),
    ),
  );
}

/// The title of a dialog on its sheet, as far below the top as it is drawn.
class _DialogTitle extends StatelessWidget {
  const _DialogTitle(this.step, {required this.top});

  final OsmlType step;
  final double top;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: top),
    child: Align(
      alignment: Alignment.topCenter,
      child: Display('Convert track', step: step),
    ),
  );
}

typedef _Part = ({
  String page,
  String state,
  Size screen,
  Rect place,
  Widget part,
});

/// Boxes, rules and sheets of the approved pages, each where it stands there.
const _parts = <_Part>[
  (
    page: 'box',
    state: 'select',
    screen: _phone,
    place: Rect.fromLTWH(274, 218, 100, 44),
    part: Box(seed: 11, child: _Label('[ ] SELECT')),
  ),
  (
    page: 'box',
    state: 'shuffle',
    screen: _phone,
    place: Rect.fromLTWH(166, 506, 146, 44),
    part: Box(seed: 153, child: _Label('>x> SHUFFLE')),
  ),
  (
    page: 'box',
    state: 'shuffle',
    screen: _desktop,
    place: Rect.fromLTWH(616, 216, 150, 44),
    part: Box(seed: 157, child: _Label('>x> SHUFFLE')),
  ),
  (
    page: 'box',
    state: 'open_player',
    screen: _desktop,
    place: Rect.fromLTWH(516, 260, 176, 44),
    part: Box(seed: 187, child: _Label('^ OPEN PLAYER')),
  ),
  (
    page: 'box',
    state: 'filled',
    screen: _desktop,
    place: Rect.fromLTWH(1045, 430, 67, 30),
    part: Box(filled: true, seed: 92, child: _Label('+ QUEUE')),
  ),
  (
    page: 'box',
    state: 'error',
    screen: _phone,
    place: Rect.fromLTWH(18, 560, 188, 44),
    part: Box(
      color: .error,
      seed: 204,
      child: _Label('x DELETE DOWNLOADS', color: .error),
    ),
  ),
  (
    page: 'box',
    state: 'error',
    screen: _desktop,
    place: Rect.fromLTWH(470, 274, 210, 44),
    part: Box(
      color: .error,
      seed: 226,
      child: _Label('x DELETE DOWNLOADS', color: .error),
    ),
  ),
  (
    page: 'rule',
    state: 'under_buttons',
    screen: _phone,
    place: Rect.fromLTWH(16, 655, 358, 12),
    part: Rule(color: .borderStrong, seed: 10),
  ),
  (
    page: 'rule',
    state: 'under_filters',
    screen: _desktop,
    place: Rect.fromLTWH(40, 168, 1200, 12),
    part: Rule(color: .borderStrong, seed: 14),
  ),
  (
    page: 'torn_sheet',
    state: 'dialog',
    screen: _phone,
    place: Rect.fromLTWH(12, 54, 359, 650),
    part: Tape.onSheet(
      child: TornSheet(child: _DialogTitle(.displaySmall, top: 27)),
    ),
  ),
  (
    page: 'torn_sheet',
    state: 'dialog',
    screen: _desktop,
    place: Rect.fromLTWH(420, 81, 440, 618),
    part: Tape.onSheet(
      child: TornSheet(child: _DialogTitle(.display, top: 23.5)),
    ),
  ),
];

void _partTests(String theme, OsmlTokens tokens) {
  for (final (:page, :state, :screen, :place, :part) in _parts) {
    testWidgets(
      'the $page of $state at ${screen.width.toInt()} fills its place, in the '
      '$theme theme',
      (tester) async {
        await captureRenders(
          tester,
          page: '${page}_$theme',
          state: state,
          widths: [screen.width],
          height: screen.height,
          builder: (_) => _pageWith(tokens, place, part),
        );

        expect(tester.takeException(), isNull);
        expect(tester.getRect(find.byWidget(part)), place);
      },
    );
  }
}

typedef _Head = ({
  String state,
  Size screen,

  /// Where the section stands on the approved page.
  Rect place,
  Section section,

  /// How far down the page the middle of the letters and the rule are.
  double letters,
  double? rule,
});

const _heads = <_Head>[
  (
    state: 'recently_played',
    screen: _phone,
    place: Rect.fromLTWH(18, 448.7, 354, 60),
    section: Section(
      'Recently played',
      heading: .display,
      seeAll: (spokenLabel: 'See all recently played', onTap: _ignore),
      ruled: false,
    ),
    letters: 472.7,
    rule: null,
  ),
  (
    state: 'recently_played',
    screen: _desktop,
    place: Rect.fromLTWH(64, 392.1, 788, 60),
    section: Section(
      'Recently played',
      heading: .display,
      seeAll: (spokenLabel: 'See all recently played', onTap: _ignore),
      ruled: false,
    ),
    letters: 416.1,
    rule: null,
  ),
  (
    state: 'recently_added',
    screen: _phone,
    place: Rect.fromLTWH(18, 263, 354, 60),
    section: Section(
      'Recently added',
      seeAll: (spokenLabel: 'See all recently added', onTap: _ignore),
    ),
    letters: 287,
    rule: 303,
  ),
  (
    state: 'recently_added',
    screen: _desktop,
    place: Rect.fromLTWH(880, 142, 336, 60),
    section: Section(
      'Recently added',
      seeAll: (spokenLabel: 'See all recently added', onTap: _ignore),
    ),
    letters: 166,
    rule: 182,
  ),
  (
    state: 'artists_played',
    screen: _phone,
    place: Rect.fromLTWH(16, 178, 358, 60),
    section: Section(
      'Artists',
      seeAll: (spokenLabel: 'See all artists', onTap: _ignore),
      seeAllInk: .firstInk,
    ),
    letters: 202,
    rule: 218,
  ),
  (
    state: 'tracks_played',
    screen: _desktop,
    place: Rect.fromLTWH(48, 174, 652, 60),
    section: Section(
      'Tracks',
      seeAll: (spokenLabel: 'See all tracks', onTap: _ignore),
      seeAllInk: .firstInk,
    ),
    letters: 198,
    rule: 214,
  ),
  (
    state: 'playback',
    screen: _phone,
    place: Rect.fromLTWH(16, 154, 358, 60),
    section: Section('Playback'),
    letters: 178,
    rule: 194,
  ),
  (
    state: 'playback',
    screen: _desktop,
    place: Rect.fromLTWH(304, 70, 440, 60),
    section: Section('Playback'),
    letters: 94,
    rule: 110,
  ),
];

void _sectionTests(String theme, OsmlTokens tokens) {
  for (final (:state, :screen, :place, :section, :letters, :rule) in _heads) {
    testWidgets(
      'the section $state at ${screen.width.toInt()} has its heading and its '
      'rule where they are drawn, in the $theme theme',
      (tester) async {
        await captureRenders(
          tester,
          page: 'section_$theme',
          state: state,
          widths: [screen.width],
          height: screen.height,
          builder: (_) => _pageWith(
            tokens,
            place,
            Align(alignment: Alignment.topLeft, child: section),
          ),
        );

        final shown = linesOf(tester, find.byType(Section));
        expect(
          [for (final line in shown) line.text],
          [
            section.title.toUpperCase(),
            if (section.seeAll != null) 'See all >',
          ],
        );
        expect(place.top + shown.first.rect.center.dy, closeTo(letters, 1));
        expect([
          for (final line in find.byType(Rule).evaluate())
            tester.getCenter(find.byWidget(line.widget)).dy,
        ], rule == null ? isEmpty : [closeTo(rule, 1)]);
      },
    );
  }
}

void _sheetOfAllTests(String theme, OsmlTokens tokens) {
  testWidgets('every box, both rules, every section and a torn sheet fit a '
      'page with larger text, in the $theme theme', (tester) async {
    for (final screen in [_phone, _desktop]) {
      await captureRenders(
        tester,
        page: 'layout_parts_$theme',
        state: 'all',
        widths: [screen.width],
        height: screen.height,
        textScales: const [1, 1.3],
        builder: (_) => _pageWith(
          tokens,
          (Offset.zero & screen).deflate(18),
          const _AllParts(),
        ),
        beforeCapture: (tester) async {
          expect(tester.takeException(), isNull);
          final page = Offset.zero & screen;
          expect(find.byType(Section), findsNWidgets(6));
          for (final section in find.byType(Section).evaluate()) {
            final box = tester.getRect(find.byWidget(section.widget));
            expect(page.expandToInclude(box), page);
          }
        },
      );
    }
  });
}

class _AllParts extends StatelessWidget {
  const _AllParts();

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 14,
    children: [
      for (final filled in [false, true])
        Row(
          spacing: 14,
          children: [
            for (final (color, name) in const [
              (OsmlColor.borderStrong, 'Border'),
              (OsmlColor.firstInk, 'Ink'),
              (OsmlColor.error, 'Error'),
            ])
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: Box(
                    color: color,
                    filled: filled,
                    seed: color.index,
                    child: _Label(name),
                  ),
                ),
              ),
          ],
        ),
      const Rule(),
      const Rule(color: .borderStrong, seed: 7),
      for (final (heading, title) in const [
        (SectionHeading.plain, 'Recently added'),
        (SectionHeading.display, 'Recently played'),
      ]) ...[
        for (final ink in SeeAllInk.values)
          Section(
            title,
            heading: heading,
            seeAll: (spokenLabel: 'See all $title', onTap: _ignore),
            seeAllInk: ink,
          ),
        Section(title, heading: heading),
      ],
      const SizedBox(
        height: 120,
        child: TornSheet(child: _Label('A torn sheet')),
      ),
    ],
  );
}
