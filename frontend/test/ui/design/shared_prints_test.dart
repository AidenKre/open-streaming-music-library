import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/toner_patch.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/image_ledger.dart';
import 'print_stage.dart';

/// Every part that is printed into images, with how many it takes standing
/// still, whether its seed can be chosen, and `others`: the same part with one
/// thing about it changed.
final _prints =
    <
      ({
        String what,
        int images,
        bool isSeeded,
        Widget Function(int seed) build,
        List<Widget> others,
      })
    >[
      (
        what: 'slab',
        images: 1,
        isSeeded: true,
        build: (seed) => Slab(seed: seed, child: _bare),
        others: const [
          Slab(ink: .second, child: _bare),
          Slab(ink: .plain, child: _bare),
          Slab(fine: true, child: _bare),
          Slab(nearSecondPrint: true, child: _bare),
          OsmlTheme(
            tokens: OsmlTokens.light,
            child: Slab(child: _bare),
          ),
        ],
      ),
      (
        what: 'toner patch',
        images: 2,
        isSeeded: true,
        build: (seed) => TonerPatch(seed: seed),
        others: const [
          TonerPatch.corner(.topLeft),
          TonerPatch.corner(.bottomLeft),
          TonerPatch(slide: Size(4, 2)),
        ],
      ),
      (
        what: 'corner patch',
        images: 2,
        isSeeded: false,
        build: (_) => const TonerPatch.corner(.topRight),
        others: const [
          TonerPatch.corner(.bottomRight),
          TonerPatch.corner(.topRight, slide: Size(4, 2)),
        ],
      ),
      (
        what: 'pair of cover plates',
        images: 2,
        isSeeded: true,
        build: (seed) => CoverPlates(seed: seed, reach: 0.3, child: _bare),
        others: const [
          CoverPlates(reach: 0.3, phase: 0.3, child: _bare),
          CoverPlates(reach: 0.9, child: _bare),
        ],
      ),
      (
        what: 'smudge',
        images: 1,
        isSeeded: true,
        build: (seed) => Smudge(shape: SmudgeShape.values[seed]),
        others: const [
          Smudge(shape: .emptyPage, phase: 0.3),
          OsmlTheme(
            tokens: OsmlTokens.light,
            child: Smudge(shape: .emptyPage),
          ),
        ],
      ),
    ];

/// The parts a phase moves, with the most images one may take.
final _moving =
    <
      ({
        String what,
        int most,
        bool stillAsAtZero,
        Widget Function(double? phase) build,
      })
    >[
      (
        what: 'toner patch',
        most: 2,
        stillAsAtZero: true,
        build: (phase) => TonerPatch(phase: phase),
      ),
      (
        what: 'corner patch',
        most: 2,
        stillAsAtZero: true,
        build: (phase) => TonerPatch.corner(.bottomLeft, phase: phase),
      ),
      (
        what: 'pair of cover plates',
        most: 16,
        stillAsAtZero: false,
        build: (phase) => CoverPlates(reach: 0.3, phase: phase, child: _bare),
      ),
      (
        what: 'smudge',
        most: 8,
        stillAsAtZero: false,
        build: (phase) => Smudge(shape: .emptyPage, phase: phase),
      ),
    ];

const _bare = SizedBox.expand();
const _size = Size.square(100);

/// The place of the print number [index], with room round it.
Offset _place(int index) =>
    Offset(40 + (index % 2) * 180, 40 + (index ~/ 2) * 160);

Rect _roomOf(int index) => (_place(index) & const Size(100, 100)).inflate(30);

Widget _at(int index, Widget print, {Size size = _size}) => Positioned(
  key: ValueKey(index),
  left: _place(index).dx,
  top: _place(index).dy,
  width: size.width,
  height: size.height,
  child: print,
);

Future<void> _show(
  WidgetTester tester,
  List<Widget> prints, {
  OsmlTokens tokens = OsmlTokens.dark,
}) => tester.pumpWidget(PrintStage(tokens: tokens, children: prints));

Future<void> _paintAgain(WidgetTester tester) async {
  for (final object in tester.allRenderObjects) {
    object.markNeedsPaint();
  }
  await tester.pump();
}

/// What the only print on the screen looks like when nothing is kept from
/// before.
Future<Uint8List> _freshly(
  WidgetTester tester,
  Widget print, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  await _show(tester, const []);
  await _show(tester, [print], tokens: tokens);
  return (await stagePixels(tester)).bytesIn(_roomOf(0));
}

void main() {
  setUpAll(loadAppFonts);

  _seedTests();
  _sharingTests();
  _differenceTests();
  _themeTests();
  _phaseTests();
  _sizeTests();
  _sharpnessTests();
  _pressTests();
}

void _seedTests() {
  for (final print in _prints.where((print) => print.isSeeded)) {
    testWidgets('one seed prints a ${print.what} alike each time, another '
        'seed does not', (tester) async {
      useScreen(tester);

      final first = await _freshly(tester, _at(0, print.build(3)));
      final again = await _freshly(tester, _at(0, print.build(3)));
      final other = await _freshly(tester, _at(0, print.build(4)));

      expect(listEquals(again, first), isTrue, reason: 'the same seed');
      expect(listEquals(other, first), isFalse, reason: 'another seed');
    });
  }
}

void _sharingTests() {
  for (final print in _prints) {
    testWidgets('a ${print.what} is printed once for all equal ones and freed '
        'with the last of them', (tester) async {
      useScreen(tester);
      final images = ImageLedger();

      await _show(tester, [_at(0, print.build(0))]);
      expect(images.made, print.images);

      await _show(tester, [_at(0, print.build(0)), _at(1, print.build(0))]);
      await _paintAgain(tester);
      expect(images.made, print.images, reason: 'a second one, painted twice');

      await _show(tester, [_at(1, print.build(0))]);
      await _paintAgain(tester);
      expect(images.made, print.images, reason: 'the first one is gone');
      expect(images.live, hasLength(print.images));

      await _show(tester, const []);
      expect(images.live, isEmpty);
    });
  }
}

void _differenceTests() {
  for (final print in _prints) {
    testWidgets('a ${print.what} beside others that differ in one thing keeps '
        'its own print', (tester) async {
      useScreen(tester);
      final variants = [
        (print.build(0), _size),
        if (print.isSeeded) (print.build(1), _size),
        (print.build(0), const Size(100, 70)),
        for (final other in print.others) (other, _size),
      ];
      final prints = [
        for (final (index, (variant, size)) in variants.indexed)
          _at(index, variant, size: size),
      ];

      await _show(tester, prints);
      final together = await stagePixels(tester);
      final seen = [
        for (var i = 0; i < prints.length; i++) together.bytesIn(_roomOf(i)),
      ];

      for (var i = 0; i < prints.length; i++) {
        for (var j = 0; j < i; j++) {
          expect(listEquals(seen[i], seen[j]), isFalse, reason: '$j and $i');
        }
        await _show(tester, const []);
        await _show(tester, [prints[i]]);
        final alone = await stagePixels(tester);
        expect(
          listEquals(alone.bytesIn(_roomOf(i)), seen[i]),
          isTrue,
          reason: 'number $i alone',
        );
      }
    });
  }
}

void _themeTests() {
  for (final print in _prints) {
    testWidgets('a changed theme prints a ${print.what} once more at most and '
        'frees the old print', (tester) async {
      useScreen(tester);
      final images = ImageLedger();
      final shown = _at(0, print.build(0));

      await _show(tester, [shown]);
      await _show(tester, [shown], tokens: OsmlTokens.light);
      final made = images.made;
      expect(made, lessThanOrEqualTo(2 * print.images));
      expect(images.live, hasLength(print.images));

      await _paintAgain(tester);
      expect(images.made, made, reason: 'painted again in the new theme');

      final changed = (await stagePixels(tester)).bytesIn(_roomOf(0));
      final fresh = await _freshly(tester, shown, tokens: OsmlTokens.light);
      expect(listEquals(changed, fresh), isTrue, reason: 'as in a new tree');
    });
  }
}

void _phaseTests() {
  for (final (:what, :most, :stillAsAtZero, :build) in _moving) {
    testWidgets('a $what that moves prints at most $most images and nothing '
        'in its second loop', (tester) async {
      useScreen(tester);
      final images = ImageLedger();
      Future<void> loop() async {
        for (var step = 0; step <= 60; step++) {
          await _show(tester, [_at(0, build(step / 60))]);
        }
      }

      await loop();
      final made = images.made;
      expect(made, inInclusiveRange(1, most));

      await loop();
      expect(images.made, made);

      await _show(tester, const []);
      expect(images.live, isEmpty);
    });

    testWidgets('a $what that stays in the tree shows each phase it is given', (
      tester,
    ) async {
      useScreen(tester);

      await _show(tester, [_at(0, build(0))]);
      await _show(tester, [_at(0, build(0.1))]);
      final moved = (await stagePixels(tester)).bytesIn(_roomOf(0));
      final before = await _freshly(tester, _at(0, build(0)));
      final after = await _freshly(tester, _at(0, build(0.1)));

      expect(listEquals(moved, before), isFalse, reason: 'the first phase');
      expect(listEquals(moved, after), isTrue, reason: 'the second phase');
    });

    testWidgets('the loop of a $what ends where it begins', (tester) async {
      useScreen(tester);

      final start = await _freshly(tester, _at(0, build(0)));
      final during = await _freshly(tester, _at(0, build(0.3)));
      final end = await _freshly(tester, _at(0, build(1)));
      final still = await _freshly(tester, _at(0, build(null)));

      expect(listEquals(during, start), isFalse, reason: 'on the way');
      expect(listEquals(end, start), isTrue, reason: 'at the end');
      expect(listEquals(still, start), stillAsAtZero, reason: 'standing still');
    });
  }
}

void _sizeTests() {
  for (final print in _prints) {
    testWidgets('a ${print.what} without room prints when it gets some, as '
        'sharp as the screen', (tester) async {
      useScreen(tester, pixelRatio: 3);
      final images = ImageLedger();

      await _show(tester, [_at(0, print.build(0), size: Size.zero)]);
      expect(tester.takeException(), isNull);

      const side = 90.0;
      await _show(tester, [
        _at(0, print.build(0), size: const Size.square(side)),
      ]);
      expect(images.live, hasLength(print.images));
      for (final image in images.live) {
        // A print may be cut to its characters, which end a little inside.
        expect(image.width, greaterThanOrEqualTo(side * 3 * 0.8));
        expect(image.height, greaterThanOrEqualTo(side * 3 * 0.8));
      }

      final shown = (await stagePixels(tester)).bytesIn(_roomOf(0));
      final alone = await _freshly(
        tester,
        _at(0, print.build(0), size: const Size.square(side)),
      );
      expect(listEquals(shown, alone), isTrue, reason: 'as in a new tree');
    });
  }
}

void _sharpnessTests() {
  for (final print in _prints) {
    testWidgets('a ${print.what} is printed anew for a screen with other '
        'pixels', (tester) async {
      final shown = _at(0, print.build(0));
      useScreen(tester, pixelRatio: 1);
      await _show(tester, [shown]);

      useScreen(tester, pixelRatio: 2);
      await tester.pump();
      final sharper = (await stagePixels(tester)).bytesIn(_roomOf(0));

      final fresh = await _freshly(tester, shown);
      expect(listEquals(sharper, fresh), isTrue);
    });
  }
}

void _pressTests() {
  const prints = <String, Widget>{
    'toner patch': TonerPatch(),
    'corner patch': TonerPatch.corner(.topLeft),
    'smudge': Smudge(shape: .emptyPage),
  };
  for (final MapEntry(key: what, value: print) in prints.entries) {
    testWidgets('a press on a $what goes to what lies behind it', (
      tester,
    ) async {
      useScreen(tester);
      var presses = 0;
      await _show(tester, [
        Positioned.fill(
          child: GestureDetector(behavior: .opaque, onTap: () => presses++),
        ),
        _at(0, print),
      ]);
      await tester.tapAt(_place(0) + _size.center(Offset.zero));
      expect(presses, 1);
    });
  }
}
