import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/contrast.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import 'print_stage.dart';

const _corner = Offset(40, 60);
const _button = Size(150, 44);

/// The labels of the approved drawing, each with the room round it that makes
/// a slab as large as the drawn one.
final _labels = <({String words, OsmlType step, EdgeInsets room})>[
  (
    words: 'Home',
    step: .title,
    room: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.2),
  ),
  (
    words: 'PAUSE',
    step: .label,
    room: const EdgeInsets.symmetric(horizontal: 56, vertical: 14.8),
  ),
  (
    words: 'Recently added',
    step: .body,
    room: const EdgeInsets.fromLTRB(44, 9.7, 150, 9.7),
  ),
];

/// [slab] alone, with its corner at [_corner].
Future<PaintedPixels> _painted(
  WidgetTester tester,
  Widget slab, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  await tester.pumpWidget(
    PrintStage(
      key: UniqueKey(),
      tokens: tokens,
      children: [Positioned(left: _corner.dx, top: _corner.dy, child: slab)],
    ),
  );
  return stagePixels(tester);
}

/// How far the print of a button's slab reaches past each side of it.
Future<({double left, double top, double right, double bottom})> _reach(
  WidgetTester tester, {
  required SlabInk ink,
  required OsmlTokens tokens,
  bool near = false,
}) async {
  final pixels = await _painted(
    tester,
    Slab(
      ink: ink,
      nearSecondPrint: near,
      child: SizedBox.fromSize(size: _button),
    ),
    tokens: tokens,
  );
  final slab = _corner & _button;
  final ground = tokens.color(.background);
  final print = pixels.boundsOf(
    slab.inflate(30),
    (color) => colourDistance(color, ground) > 0.15,
  )!;
  return (
    left: slab.left - print.left,
    top: slab.top - print.top,
    right: print.right - slab.right,
    bottom: print.bottom - slab.bottom,
  );
}

void main() {
  setUpAll(loadAppFonts);

  _inkTests();
  _closedTests();
  _labelTests();
  _rimTests();
  _fineTests();
  _pressTests();
}

void _inkTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the second print stands to the right and below, 5 pixels off '
        'or 3, and a plain slab has none, $theme', (tester) async {
      useScreen(tester);

      for (final ink in SlabInk.values) {
        final hasSecondPrint = switch (ink) {
          .first || .second => true,
          .plain => false,
        };
        final far = await _reach(tester, ink: ink, tokens: tokens);
        expect(far.left, lessThan(2), reason: ink.name);
        expect(far.top, lessThan(2), reason: ink.name);
        if (!hasSecondPrint) {
          expect(far.right, lessThan(2), reason: ink.name);
          expect(far.bottom, lessThan(2), reason: ink.name);
          continue;
        }
        final near = await _reach(tester, ink: ink, tokens: tokens, near: true);
        expect(far.right, inInclusiveRange(3, 7), reason: ink.name);
        expect(far.bottom, inInclusiveRange(3, 7), reason: ink.name);
        expect(far.right - near.right, closeTo(2, 0.75), reason: ink.name);
        expect(far.bottom - near.bottom, closeTo(2, 0.75), reason: ink.name);
      }
    });

    testWidgets('each slab shows its own ink beside the paper, $theme', (
      tester,
    ) async {
      useScreen(tester);
      const slab = Rect.fromLTWH(40, 60, 150, 44);

      for (final ink in SlabInk.values) {
        final inks = switch (ink) {
          .first => (true, false),
          .second => (false, true),
          .plain => (false, false),
        };
        final pixels = await _painted(
          tester,
          Slab(
            ink: ink,
            child: SizedBox.fromSize(size: _button),
          ),
          tokens: tokens,
        );
        bool has(OsmlColor token) => pixels
            .coloursIn(slab.inflate(10))
            .any((color) => colourDistance(color, tokens.color(token)) < 0.03);

        expect((has(.firstInk), has(.secondInk)), inks, reason: ink.name);
      }
    });
  }
}

/// Expects a slab in [ink] of [size] to have no holes where a label can stand:
/// the label's colour is readable on every pixel, and enough of them are paper.
Future<void> _expectClosed(
  WidgetTester tester,
  SlabInk ink,
  Size size,
  OsmlTokens tokens,
) async {
  final pixels = await _painted(
    tester,
    Slab(
      ink: ink,
      child: SizedBox.fromSize(size: size),
    ),
    tokens: tokens,
  );
  final body = (_corner & size).deflate(5);
  for (final color in pixels.coloursIn(body)) {
    expect(
      contrastRatio(tokens.color(.textInverse), color),
      greaterThanOrEqualTo(4.5),
      reason: '$color on a ${ink.name} slab of $size',
    );
  }

  final printed = pixels.pixelsIn(body).toList();
  final paper = tokens.color(.text);
  final inPaper = printed.where(
    (pixel) => colourDistance(pixel.color, paper) < 0.03,
  );
  expect(
    inPaper.length / printed.length,
    greaterThan(0.25),
    reason: 'typed in the paper colour, ${ink.name} at $size',
  );
}

void _closedTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a slab is closed wherever a label can stand on it, $theme', (
      tester,
    ) async {
      useScreen(tester);

      for (final ink in SlabInk.values) {
        for (final size in const [Size(56, 27), _button, Size(330.5, 38)]) {
          await _expectClosed(tester, ink, size, tokens);
        }
      }
    });
  }
}

/// The pixels round the letters of a label, by how near they are.
typedef _Letters = ({
  Set<Offset> cores,
  Set<Offset> rim,
  Set<Offset> round,
  Set<Offset> wide,
});

/// Where the letters of [label] stand when it is painted at [_corner]: their
/// solid pixels, and the bare ones up to 1, 2.5 and 3 pixels from them.
Future<_Letters> _lettersOf(WidgetTester tester, Widget label) async {
  final pixels = await _painted(
    tester,
    DefaultTextStyle.merge(
      style: const TextStyle(color: Color(0xFF000000)),
      child: ColoredBox(color: const Color(0xFFFFFFFF), child: label),
    ),
  );
  final place = tester.getRect(find.byWidget(label));
  final cores = <Offset>{};
  final bare = <Offset>{};
  for (final (:at, :color) in pixels.pixelsIn(place)) {
    if (color.r < 0.02) cores.add(at);
    if (color.r == 1) bare.add(at);
  }
  // Two pixels of the picture are one logical pixel.
  Set<Offset> within(int distance) => {
    for (final core in cores)
      for (var x = -distance; x <= distance; x++)
        for (var y = -distance; y <= distance; y++)
          if (x * x + y * y <= distance * distance) core + Offset(x / 2, y / 2),
  }.intersection(bare);
  return (cores: cores, rim: within(2), round: within(5), wide: within(6));
}

/// The part of [places] in [colours] that [matches] picks.
double _share(
  Set<Offset> places,
  Map<Offset, Color> colours,
  bool Function(Color color) matches,
) => places.where((at) => matches(colours[at]!)).length / places.length;

/// Expects [label] on a slab in [ink] to be inverse text with flat paper round
/// its [letters], and nothing near them that makes it hard to read.
Future<void> _expectReadable(
  WidgetTester tester,
  Widget label,
  _Letters letters,
  SlabInk ink,
  OsmlTokens tokens, {
  required String reason,
}) async {
  final pixels = await _painted(
    tester,
    Slab(ink: ink, child: label),
    tokens: tokens,
  );
  final place = tester.getRect(find.byWidget(label));
  final colours = {
    for (final (:at, :color) in pixels.pixelsIn(place)) at: color,
  };
  final paper = tokens.color(.text);
  final inverse = tokens.color(.textInverse);

  final inInverse = _share(
    letters.cores,
    colours,
    (color) => colourDistance(color, inverse) < 0.03,
  );
  expect(inInverse, greaterThan(0.95), reason: 'the letters, $reason');

  final flat = _share(
    letters.rim,
    colours,
    (color) => colourDistance(color, paper) < 0.04,
  );
  expect(flat, greaterThan(0.95), reason: 'the rim, $reason');

  final readable = _share(
    letters.round,
    colours,
    (color) => contrastRatio(inverse, color) >= 4.5,
  );
  expect(readable, 1, reason: 'round the letters, $reason');
}

Future<void> _expectReadableInEveryInk(
  WidgetTester tester,
  Widget label,
  OsmlTokens tokens, {
  required String reason,
}) async {
  final letters = await _lettersOf(tester, label);
  expect(letters.cores, isNotEmpty);
  for (final ink in SlabInk.values) {
    await _expectReadable(
      tester,
      label,
      letters,
      ink,
      tokens,
      reason: '$reason on a ${ink.name} slab',
    );
  }
}

void _labelTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a label is in the inverse colour, has flat paper round each '
        'letter and keeps 4.5:1 against what is printed there, $theme', (
      tester,
    ) async {
      useScreen(tester);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      for (final scale in [1.0, 1.3]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        for (final (:words, :step, :room) in _labels) {
          await _expectReadableInEveryInk(
            tester,
            Padding(
              padding: room,
              child: Text(words, style: tokens.type(step)),
            ),
            tokens,
            reason: '$words at $scale',
          );
        }
      }
    });
  }
}

void _rimTests() {
  testWidgets('the rim of a label grows with letters above the body size and '
      'with the text scale', (tester) async {
    useScreen(tester);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final body = OsmlTokens.dark.type(.body);
    final paper = OsmlTokens.dark.color(.text);

    // The part of the bare pixels up to 3 pixels from the letters that is flat
    // paper: in the drawing the rim is 1.8 pixels wide at the body size.
    Future<double> flatAt({required double size, required double scale}) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      final style = body.copyWith(fontSize: body.fontSize! * size);
      Widget framed(Widget text) =>
          Padding(padding: const EdgeInsets.all(12), child: text);
      final letters = await _lettersOf(
        tester,
        framed(Text('Pause', style: style)),
      );
      final pixels = await _painted(
        tester,
        Slab(child: framed(SlabLabel('Pause', style: style))),
      );
      final slab = tester.getRect(find.byType(Slab));
      return _share(letters.wide, {
        for (final (:at, :color) in pixels.pixelsIn(slab)) at: color,
      }, (color) => colourDistance(color, paper) < 0.04);
    }

    expect(await flatAt(size: 1, scale: 1), lessThan(0.9));
    expect(await flatAt(size: 2, scale: 1), greaterThan(0.95));
    expect(await flatAt(size: 1, scale: 2), greaterThan(0.95));
  });
}

void _fineTests() {
  testWidgets('a slab lower than 36 pixels always has the small characters, '
      'one of 36 only when it is fine', (tester) async {
    useScreen(tester);
    Future<Uint8List> printed(double height, {required bool fine}) async =>
        (await _painted(
          tester,
          Slab(
            fine: fine,
            child: SizedBox(width: 120, height: height),
          ),
        )).bytesIn((_corner & Size(120, height)).inflate(10));

    expect(
      listEquals(
        await printed(35.5, fine: false),
        await printed(35.5, fine: true),
      ),
      isTrue,
      reason: '35.5 pixels high',
    );
    expect(
      listEquals(await printed(36, fine: false), await printed(36, fine: true)),
      isFalse,
      reason: '36 pixels high',
    );
  });
}

void _pressTests() {
  testWidgets('a slab is as large as its child, which takes the presses on it '
      'and none beside it', (tester) async {
    useScreen(tester);
    final pressed = <String>[];
    await tester.pumpWidget(
      PrintStage(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: .opaque,
              onTap: () => pressed.add('behind'),
            ),
          ),
          Positioned(
            left: _corner.dx,
            top: _corner.dy,
            child: Slab(
              child: GestureDetector(
                behavior: .opaque,
                onTap: () => pressed.add('child'),
                child: SizedBox.fromSize(size: _button),
              ),
            ),
          ),
        ],
      ),
    );
    final slab = tester.getRect(find.byType(Slab));
    expect(slab, _corner & _button);

    await tester.tapAt(slab.center);
    await tester.tapAt(slab.centerRight + const Offset(3, 0));
    await tester.tapAt(slab.bottomCenter + const Offset(0, 3));
    expect(pressed, ['child', 'behind', 'behind']);
  });
}
