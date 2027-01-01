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
import 'approved_places.dart' show approvedFrameTimes;
import 'print_stage.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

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

_Part _smudge(Offset center, double radius, SmudgeShape shape) => (
  at: Rect.fromCircle(center: center, radius: radius),
  build: (_) => Smudge(shape: shape),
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

/// The parts that stand on approved pages, each where its page has it.
final _pages = <_Page>[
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
    name: 'edge_empty',
    size: _compact,
    moves: false,
    parts: [
      _smudge(const Offset(300, 640), 90, .emptyPage),
      _button(const Rect.fromLTWH(16, 409, 173, 44), '+', 'Upload'),
    ],
  ),
  (
    name: 'edge_empty',
    size: _wide,
    moves: false,
    parts: [
      _smudge(const Offset(300, 600), 120, .emptyPageWide),
      _smudge(const Offset(1000, 250), 110, .besideEmptyPage),
      _button(const Rect.fromLTWH(414, 493, 220, 48), '+', 'Upload files'),
    ],
  ),
  (
    name: 'edge_error',
    size: _wide,
    moves: false,
    parts: [
      _smudge(const Offset(1040, 560), 120, .errorPageFoot),
      _smudge(const Offset(200, 240), 100, .errorPageTop),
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
        final frames = moves ? approvedFrameTimes : const {'still': null};
        final first = frames.keys.first;

        for (final MapEntry(key: frame, value: time) in frames.entries) {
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
                  child: build(
                    time == null ? null : time.inMilliseconds / 10000,
                  ),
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
