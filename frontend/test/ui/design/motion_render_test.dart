import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// The times the approved pages are drawn at, by the name of the picture.
const _times = {
  't00': Duration.zero,
  't13': Duration(milliseconds: 1300),
  't26': Duration(milliseconds: 2600),
  't39': Duration(milliseconds: 3900),
};

// The sample content of the approved pages.
const _title = 'Symphony No. 5 in C Minor, Op. 67 (Live, 1977)';
const _artist = 'The Philharmonic Orchestra of the North';
const _hovered = 'Velvet Notes (Extended Session Take, Remastered 2024)';

const _semibold = TextStyle(fontWeight: FontWeight.w600);

/// The title of the playing row.
const _playing = TextStyle(fontWeight: FontWeight(650));

/// The parts of an approved page at one size, each where it is drawn there.
typedef _Page = ({
  String name,
  Size size,
  bool motion,
  List<Widget> Function(OsmlTokens osml) parts,
});

final _pages = <_Page>[
  (name: 'marquee_rows', size: _compact, motion: true, parts: _rowsCompact),
  (name: 'marquee_rows', size: _wide, motion: true, parts: _rowsWide),
  (name: 'marquee_player', size: _compact, motion: true, parts: _playerCompact),
  (name: 'marquee_player', size: _wide, motion: true, parts: _playerWide),
  (name: 'marquee_reduce', size: _compact, motion: false, parts: _miniPlayer),
  (name: 'marquee_reduce', size: _wide, motion: false, parts: _playerBar),
  (name: 'edge_loading', size: _compact, motion: true, parts: _loadingCompact),
  (name: 'edge_loading', size: _wide, motion: true, parts: _loadingWide),
  (
    name: 'still_loading',
    size: _compact,
    motion: false,
    parts: _loadingCompact,
  ),
];

void main() {
  setUpAll(loadAppFonts);

  _pageTests();
}

void _pageTests() {
  for (final page in _pages) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      testWidgets('the moving parts of ${page.name} at ${page.size.width} lay '
          'out in the $theme theme at every time', (tester) async {
        for (final MapEntry(key: name, value: time) in _times.entries) {
          await captureRenders(
            tester,
            page: page.name,
            state: '${theme}_$name',
            widths: [page.size.width],
            textScales: const [1, 1.3],
            height: page.size.height,
            builder: (context) => _ground(page, tokens),
            beforeCapture: (tester) => tester.pump(time),
          );

          expect(tester.takeException(), isNull, reason: name);
        }
      });
    }
  }
}

Widget _ground(_Page page, OsmlTokens tokens) => OsmlTheme(
  tokens: tokens,
  child: OsmlMotion(
    allowed: page.motion,
    child: DefaultTextStyle.merge(
      style: TextStyle(color: tokens.color(.text)),
      child: ColoredBox(
        color: tokens.color(.background),
        child: ShimmerGroup(child: Stack(children: page.parts(tokens))),
      ),
    ),
  ),
);

Widget _marquee(
  Offset at,
  double width,
  List<MarqueeLine> lines, {
  double spacing = 0,
}) => Positioned(
  left: at.dx,
  top: at.dy,
  width: width,
  child: Align(
    alignment: Alignment.topLeft,
    heightFactor: 1,
    child: Marquee(lines: lines, spacing: spacing),
  ),
);

/// The ground of the playing row.
Widget _selected(OsmlTokens osml, Rect row) => Positioned.fromRect(
  rect: row,
  child: ColoredBox(color: osml.color(.selection)),
);

TextStyle _muted(OsmlTokens osml) => TextStyle(color: osml.color(.textMuted));

List<Widget> _rowsCompact(OsmlTokens osml) => [
  _selected(osml, const Rect.fromLTWH(8, 168, 374, 44)),
  _marquee(const Offset(50, 173.5), 144, const [
    MarqueeLine(_title, style: _playing),
  ]),
  ..._miniPlayer(osml),
];

List<Widget> _rowsWide(OsmlTokens osml) => [
  _selected(osml, const Rect.fromLTWH(464, 382, 758, 41)),
  _marquee(const Offset(546, 393.5), 164, const [
    MarqueeLine(_title, style: _playing),
  ]),
  _marquee(const Offset(546, 437.5), 154, const [MarqueeLine(_hovered)]),
  ..._playerBar(osml),
];

/// Title and artist in the mini player.
List<Widget> _miniPlayer(OsmlTokens osml) => [
  _marquee(const Offset(66, 742), 172, spacing: 1.5, [
    const MarqueeLine(_title, style: _semibold),
    MarqueeLine(_artist, step: .detail, style: _muted(osml)),
  ]),
];

/// Title and artist in the bar of a wide window.
List<Widget> _playerBar(OsmlTokens osml) => [
  _marquee(const Offset(96, 749.5), 160, spacing: 1, [
    const MarqueeLine(_title, style: _semibold),
    MarqueeLine(_artist, style: _muted(osml)),
  ]),
];

List<Widget> _playerCompact(OsmlTokens osml) => [
  _headlineOverArtist(
    const Rect.fromLTRB(18, 275.5, 372, 325.5),
    step: .display,
    artist: MarqueeLine('$_artist  ·  Salt and Signal', style: _muted(osml)),
  ),
];

List<Widget> _playerWide(OsmlTokens osml) => [
  _headlineOverArtist(
    const Rect.fromLTRB(540, 119.5, 1216, 196),
    step: .displayPlayer,
    artist: const MarqueeLine(_artist, step: .artistPlayer),
    artistIndent: 2,
  ),
];

/// The long title in a headline [step] and [artist] under it. At 100% the
/// headline fills [place], and [artist] begins at its foot; both grow with the
/// text size.
Widget _headlineOverArtist(
  Rect place, {
  required OsmlType step,
  required MarqueeLine artist,
  double artistIndent = 0,
}) {
  final style = OsmlTokens.dark.type(step);
  final lineHeight = (style.fontSize! * style.height!).roundToDouble();
  return Positioned(
    left: place.left,
    top: place.top,
    width: place.width,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The drawing has them closer than the line of the headline is high.
        Align(
          alignment: Alignment.topLeft,
          heightFactor: place.height / lineHeight,
          child: Marquee(
            lines: [MarqueeLine(_title.toUpperCase(), step: step)],
          ),
        ),
        Padding(
          padding: EdgeInsets.only(left: artistIndent),
          child: Marquee(lines: [artist]),
        ),
      ],
    ),
  );
}

List<Widget> _loadingCompact(OsmlTokens osml) => [
  ..._loadingCovers(const Offset(22, 214), count: 3, size: 102, gap: 22),
  ..._loadingRows(const Rect.fromLTRB(18, 445, 372, 675)),
];

List<Widget> _loadingWide(OsmlTokens osml) => [
  ..._loadingCovers(const Offset(46, 252), count: 7, size: 150, gap: 25),
  ..._loadingRows(const Rect.fromLTRB(40, 555, 1240, 693)),
];

List<Widget> _loadingCovers(
  Offset at, {
  required int count,
  required double size,
  required double gap,
}) => [
  for (var tile = 0; tile < count; tile++) ...[
    Positioned(
      left: at.dx + tile * (size + gap),
      top: at.dy,
      width: size,
      height: size,
      child: CoverShimmer(seed: tile),
    ),
    Positioned(
      left: at.dx + tile * (size + gap),
      top: at.dy + size + 13,
      width: size,
      child: NameShimmer(seed: tile),
    ),
  ],
];

/// As many rows as fill [area].
List<Widget> _loadingRows(Rect area) => [
  Positioned.fromRect(
    rect: area,
    child: Column(
      children: [
        for (var row = 0; row < area.height ~/ 46; row++) RowShimmer(seed: row),
      ],
    ),
  ),
];
