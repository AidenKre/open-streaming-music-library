import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/page_ground.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/toner_patch.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'print_stage.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// The seconds at which the approved pages that move were drawn, by the name
/// of the picture.
const _frames = {'t00': 0.0, 't13': 1.3, 't26': 2.6, 't39': 3.9};

/// One of the parts at its place on an approved page. Its [build] gets the
/// phase of a loop of 10 seconds, null on a page that stands still.
typedef _Part = ({Rect at, Widget Function(double? phase) build});

typedef _Page = ({String name, Size size, bool moves, List<_Part> parts});

_Part _patch(Rect at, {required Size slide}) =>
    (at: at, build: (phase) => TonerPatch(slide: slide, phase: phase));

/// Plates under a cover that is turned by [degrees].
_Part _plates(Rect at, {required double reach, double degrees = -1.2}) => (
  at: at,
  build: (phase) => CoverPlates(
    reach: reach,
    phase: phase,
    child: Transform.rotate(
      angle: degrees * pi / 180,
      child: const _BlankCover(),
    ),
  ),
);

_Part _smudge(
  Offset center,
  double radius,
  SmudgeStrokes strokes, {
  int seed = 0,
}) => (
  at: Rect.fromCircle(center: center, radius: radius),
  build: (_) => Smudge(strokes: strokes, place: center, seed: seed),
);

/// The main button of a page, with its sign and its name.
_Part _button(Rect at, String sign, String name) => (
  at: at,
  build: (_) => Semantics(
    button: true,
    label: name,
    excludeSemantics: true,
    child: Slab(
      seed: name.length + at.width.round(),
      child: Center(child: _ButtonLabel(sign, name)),
    ),
  ),
);

/// The chosen page in the bar, a little turned.
_Part _chosenTab(
  Rect at,
  Widget label, {
  required int seed,
  bool fine = false,
}) => (
  at: at,
  build: (_) => Transform.rotate(
    angle: -1.5 * pi / 180,
    child: Slab(
      ink: .second,
      nearSecondPrint: true,
      fine: fine,
      seed: seed,
      child: Center(child: label),
    ),
  ),
);

/// What a list or a menu marks with a slab inside the [at] that is pressed.
_Part _chosen(Rect at, String label, EdgeInsets inset, Slab slab) => (
  at: at,
  build: (_) => Semantics(
    label: label,
    onTap: () {},
    excludeSemantics: true,
    child: Padding(padding: inset, child: slab),
  ),
);

/// The parts on each approved page that has them, where that page has them.
final _pages = <_Page>[
  (
    name: 'home',
    size: _compact,
    moves: true,
    parts: [
      _patch(const Rect.fromLTWH(312, 142, 66, 82), slide: const Size(4, 4)),
      _plates(
        const Rect.fromLTWH(26, 146, 136, 136),
        reach: 0.42,
        degrees: -1.8,
      ),
      _button(const Rect.fromLTWH(20, 350, 150, 44), '||', 'Pause'),
      _chosenTab(
        const Rect.fromLTWH(10, 789, 78, 40),
        const _CompactTab(),
        seed: 11,
        fine: true,
      ),
    ],
  ),
  (
    name: 'home',
    size: _wide,
    moves: true,
    parts: [
      _patch(const Rect.fromLTWH(714, 260, 134, 124), slide: const Size(6, 5)),
      _plates(
        const Rect.fromLTWH(64, 100, 236, 236),
        reach: 0.8,
        degrees: -1.4,
      ),
      _button(const Rect.fromLTWH(352, 260, 150, 44), '||', 'Pause'),
      _chosenTab(
        const Rect.fromLTWH(167, 19, 56, 27),
        const _Label('Home', size: 15.03),
        seed: 9,
      ),
    ],
  ),
  (
    name: 'player',
    size: _compact,
    moves: true,
    parts: [
      _patch(const Rect.fromLTWH(130, -36, 150, 56), slide: const Size(10, 2)),
      _plates(const Rect.fromLTWH(97, 54, 196, 196), reach: 0.5),
    ],
  ),
  (
    name: 'player',
    size: _wide,
    moves: true,
    parts: [
      _patch(const Rect.fromLTWH(40, 750, 440, 80), slide: const Size(14, 4)),
      _plates(const Rect.fromLTWH(72, 104, 380, 380), reach: 1.1, degrees: -1),
    ],
  ),
  (
    name: 'album',
    size: _compact,
    moves: false,
    parts: [
      _patch(const Rect.fromLTWH(262, 4, 116, 30), slide: const Size(5, 2)),
      _button(const Rect.fromLTWH(18, 506, 136, 44), '|>', 'Play'),
    ],
  ),
  (
    name: 'album',
    size: _wide,
    moves: false,
    parts: [
      _plates(const Rect.fromLTWH(60, 136, 336, 336), reach: 0.9),
      _button(const Rect.fromLTWH(470, 216, 132, 44), '|>', 'Play'),
    ],
  ),
  (
    name: 'album_docked',
    size: _wide,
    moves: false,
    parts: [_plates(const Rect.fromLTWH(60, 136, 236, 236), reach: 0.9)],
  ),
  (
    name: 'edge_empty',
    size: _compact,
    moves: false,
    parts: [
      _smudge(const Offset(300, 640), 90, .level),
      _button(const Rect.fromLTWH(16, 409, 173, 44), '+', 'Upload'),
    ],
  ),
  (
    name: 'edge_empty',
    size: _wide,
    moves: false,
    parts: [
      _smudge(const Offset(300, 600), 120, .level),
      _smudge(const Offset(1000, 250), 110, .slanted),
      _button(const Rect.fromLTWH(414, 493, 220, 48), '+', 'Upload files'),
    ],
  ),
  (
    name: 'edge_error',
    size: _wide,
    moves: false,
    parts: [
      _smudge(const Offset(1040, 560), 120, .level, seed: -2),
      _smudge(const Offset(200, 240), 100, .slanted),
    ],
  ),
  (
    name: 'settings',
    size: _compact,
    moves: false,
    parts: [
      (
        at: const Rect.fromLTWH(334, 0, 56, 52),
        build: (phase) => TonerPatch.corner(.topRight, phase: phase),
      ),
    ],
  ),
  (
    name: 'search_none',
    size: _wide,
    moves: false,
    parts: [
      (
        at: const Rect.fromLTWH(0, 680, 400, 120),
        build: (phase) => TonerPatch.corner(.bottomLeft, phase: phase),
      ),
    ],
  ),
  (
    name: 'albums_sort',
    size: _compact,
    moves: false,
    parts: [
      _chosen(
        const Rect.fromLTWH(20, 254, 232, 44),
        'sort Recently added',
        const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
        const Slab(
          nearSecondPrint: true,
          seed: 67,
          child: _RowLabel('Recently added'),
        ),
      ),
    ],
  ),
  (
    name: 'albums_select',
    size: _compact,
    moves: false,
    parts: [
      _chosen(
        const Rect.fromLTWH(204, 282, 44, 44),
        'check',
        const EdgeInsets.all(5),
        const Slab(
          ink: .plain,
          seed: 41,
          child: Center(child: _Label('√', size: 20)),
        ),
      ),
    ],
  ),
];

/// Where a cover will be: it hides the plates under it.
class _BlankCover extends StatelessWidget {
  const _BlankCover();

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(color: Color(0xFF2A2350), child: SizedBox.expand());
}

/// A label in bold letters, each [spacing] further from the next.
class _Label extends StatelessWidget {
  const _Label(this.words, {this.size = 12.66, this.spacing = 0});

  final String words;
  final double size;
  final double spacing;

  @override
  Widget build(BuildContext context) => SlabLabel(
    words,
    style: OsmlTokens.dark
        .type(.title)
        .copyWith(fontSize: size, letterSpacing: spacing, height: 1.264),
  );
}

/// The sign of a button and its name in spaced capitals.
class _ButtonLabel extends StatelessWidget {
  const _ButtonLabel(this.sign, this.name);

  final String sign;
  final String name;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: .min,
    spacing: 9,
    children: [
      _Label(sign, size: 14, spacing: -0.45),
      _Label(name.toUpperCase(), spacing: 1.4),
    ],
  );
}

/// The sign of a page over its name, as the compact bar has them.
class _CompactTab extends StatelessWidget {
  const _CompactTab();

  @override
  Widget build(BuildContext context) => const Stack(
    alignment: .topCenter,
    children: [
      Positioned(top: 3, child: _Label(r'/^\', size: 15)),
      Positioned(top: 21, child: _Label('Home')),
    ],
  );
}

/// The label of a chosen row, with its tick.
class _RowLabel extends StatelessWidget {
  const _RowLabel(this.words);

  final String words;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const SizedBox(width: 17.7),
      const _Label('√', size: 20),
      const SizedBox(width: 15.7),
      _Label(words, size: 14.24),
    ],
  );
}

/// The slab in its three inks at the size of a tab, a button and a wide row.
class _SlabSheet extends StatelessWidget {
  const _SlabSheet();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      crossAxisAlignment: .start,
      spacing: 24,
      children: [
        for (final ink in SlabInk.values) ...[
          Slab(
            ink: ink,
            nearSecondPrint: true,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
              child: _Label('Albums', size: 15.03),
            ),
          ),
          Slab(
            ink: ink,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 36, vertical: 14),
              child: _ButtonLabel('|>', 'Play'),
            ),
          ),
          Slab(
            ink: ink,
            nearSecondPrint: true,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 9),
              child: _RowLabel('Recently added'),
            ),
          ),
        ],
      ],
    ),
  );
}

void main() {
  setUpAll(loadAppFonts);

  _pageRenders();
  _sheetRenders();
}

Future<void> _capture(
  WidgetTester tester, {
  required String state,
  required Size size,
  required OsmlTokens tokens,
  required List<Widget> children,
  List<double> textScales = const [1],
}) => captureRenders(
  tester,
  page: 'printed_parts',
  state: state,
  widths: [size.width],
  height: size.height,
  textScales: textScales,
  builder: (_) => PrintStage(
    tokens: tokens,
    children: [
      const Positioned.fill(child: PageGround()),
      ...children,
    ],
  ),
);

void _pageRenders() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    for (final (:name, :size, :moves, :parts) in _pages) {
      testWidgets('the printed parts stand on the $name page at ${size.width} '
          'as drawn, $theme', (tester) async {
        final frames = moves ? _frames : const {'still': null};
        final first = frames.keys.first;

        for (final MapEntry(key: frame, value: seconds) in frames.entries) {
          await _capture(
            tester,
            state: '${name}_${theme}_$frame',
            size: size,
            tokens: tokens,
            textScales: frame == first ? const [1, 1.3] : const [1],
            children: [
              for (final (:at, :build) in parts)
                Positioned.fromRect(
                  rect: at,
                  child: build(seconds == null ? null : seconds / 10),
                ),
            ],
          );
          expect(tester.takeException(), isNull);
        }
      });
    }
  }
}

void _sheetRenders() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the slab in its three inks holds a tab, a button and a wide '
        'row at both text sizes, $theme', (tester) async {
      await _capture(
        tester,
        state: 'slabs_$theme',
        size: _compact,
        tokens: tokens,
        textScales: const [1, 1.3],
        children: const [Positioned.fill(child: _SlabSheet())],
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(Slab), findsNWidgets(3 * SlabInk.values.length));
    });
  }
}
