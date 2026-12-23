import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/typed_frame.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_pixels.dart';
import 'motion_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _waveTests();
  _coverTests();
  _dashTests();
  _outlineTests();
  _groupTests();
}

void _waveTests() {
  test('the wave goes from 0.3 to 1 in 2 s, along a place and from one to the '
      'next', () {
    for (final (milliseconds, seed, along, strength) in [
      (0, 0, 0.0, 0.475),
      (500, 0, 0.0, 0.3),
      (1000, 0, 0.0, 0.475),
      (1500, 0, 0.0, 1.0),
      (3500, 0, 0.0, 1.0),
      // The wave comes to what is further along later.
      (0, 0, 0.25, 1.0),
      (500, 0, 0.25, 0.475),
      // And to the next place 0.44 s later.
      (940, 1, 0.0, 0.3),
      (1940, 1, 0.0, 1.0),
      (820, 3, 0.0, 1.0),
    ]) {
      expect(
        shimmerWave(
          Duration(milliseconds: milliseconds),
          seed: seed,
          along: along,
        ),
        closeTo(strength, 1e-6),
        reason: 'place $seed at $along after $milliseconds ms',
      );
    }
  });
}

/// How much ink [area] of [part] has after each of [times], in one run.
Future<List<double>> _inkAfter(
  WidgetTester tester,
  Widget part,
  Rect area,
  List<int> times,
) async {
  useStageScreen(tester);
  await tester.pumpWidget(
    MotionStage(
      key: UniqueKey(),
      room: const BoxConstraints.tightFor(width: 300),
      child: Align(alignment: Alignment.topLeft, heightFactor: 1, child: part),
    ),
  );
  await tester.pump();
  final ink = <double>[];
  var now = 0;
  for (final time in times) {
    await tester.pump(Duration(milliseconds: time - now));
    now = time;
    final pixels = await stagePixels(tester);
    ink.add(pixels.inkOn(OsmlTokens.dark.color(.background), onStage(area)));
  }
  return ink;
}

void _coverTests() {
  const cover = SizedBox.square(dimension: 102, child: CoverShimmer());
  const upperLeft = Rect.fromLTWH(0, 0, 51, 51);
  const lowerRight = Rect.fromLTWH(51, 51, 51, 51);

  testWidgets('the heavy band of a cover place crosses from its upper left to '
      'its lower right and back in 2 s', (tester) async {
    const times = [0, 1000, 2000];
    final first = await _inkAfter(tester, cover, upperLeft, times);
    final last = await _inkAfter(tester, cover, lowerRight, times);

    expect(first[0], greaterThan(last[0] * 2));
    expect(last[1], greaterThan(first[1] * 2));
    expect(first[2], closeTo(first[0], 1e-9));
    expect(last[2], closeTo(last[0], 1e-9));
  });

  testWidgets('the band reaches a later cover place later', (tester) async {
    const third = SizedBox.square(dimension: 102, child: CoverShimmer(seed: 3));
    final first = await _inkAfter(tester, third, upperLeft, [0]);
    final last = await _inkAfter(tester, third, lowerRight, [0]);

    // 0.9 s behind the first place, whose band is at the upper left now.
    expect(last[0], greaterThan(first[0] * 1.5));
  });

  testWidgets('a cover place fills its box, and its neighbour is printed '
      'otherwise', (tester) async {
    useStageScreen(tester);
    Future<PaintedPixels> drawn(int seed) async {
      await tester.pumpWidget(
        MotionStage(
          motion: false,
          child: SizedBox.square(
            dimension: 102,
            child: CoverShimmer(seed: seed),
          ),
        ),
      );
      return stagePixels(tester);
    }

    final first = await drawn(0);
    final second = await drawn(1);
    const box = Rect.fromLTWH(0, 0, 102, 102);

    final bounds = first.boundsOf(onStage(box), isInk)!;
    expect(bounds.width, greaterThan(85));
    expect(bounds.height, greaterThan(80));
    expect(first.bytesIn(onStage(box)), isNot(second.bytesIn(onStage(box))));
  });
}

void _dashTests() {
  for (final (what, part, area, faint, strong) in [
    (
      'the outline of the cover in a row',
      const RowShimmer(seed: 1),
      const Rect.fromLTRB(-4, 0, 45, 46),
      940,
      1940,
    ),
    (
      'the first line under a cover',
      const SizedBox(width: 102, child: NameShimmer(seed: 1)),
      const Rect.fromLTRB(-4, 2, 106, 16),
      1140,
      2140,
    ),
    (
      'the second line under a cover',
      const SizedBox(width: 102, child: NameShimmer(seed: 1)),
      const Rect.fromLTRB(-4, 20, 106, 34),
      1340,
      2340,
    ),
  ]) {
    testWidgets('$what fades to 0.3 of its strength when the wave has passed '
        'it', (tester) async {
      final ink = await _inkAfter(tester, part, area, [faint, strong]);

      expect(ink[1], greaterThan(0));
      expect(ink[0] / ink[1], closeTo(0.3, 0.05));
    });
  }

  testWidgets('a row is 46 px high, the names under a cover 36, and the names '
      'in two rows end in different places', (tester) async {
    useStageScreen(tester);
    Future<double> endOfName(int seed) async {
      await tester.pumpWidget(
        MotionStage(
          motion: false,
          room: const BoxConstraints(maxWidth: 300),
          child: RowShimmer(seed: seed),
        ),
      );
      expect(tester.getSize(find.byType(RowShimmer)), const Size(300, 46));
      final pixels = await stagePixels(tester);
      const names = Rect.fromLTRB(48, 0, 250, 46);
      return pixels.boundsOf(onStage(names), isInk)!.right;
    }

    expect(await endOfName(0), isNot(closeTo(await endOfName(1), 3)));

    await tester.pumpWidget(
      const MotionStage(child: SizedBox(width: 102, child: NameShimmer())),
    );
    expect(tester.getSize(find.byType(NameShimmer)), const Size(102, 36));
  });
}

/// The frame of a cover that loads in the first row, at time zero.
class _LoadingFrame extends CustomPainter {
  const _LoadingFrame();

  @override
  void paint(Canvas canvas, Size size) {
    final ink = OsmlTokens.dark.color(.borderStrong);
    paintFrame(
      canvas,
      const Rect.fromLTWH(2, 5, 36, 36),
      marks: .loading,
      ink: ink.withValues(alpha: ink.a * 0.8 * 0.475),
      seed: 80,
    );
  }

  @override
  bool shouldRepaint(_LoadingFrame old) => false;
}

void _outlineTests() {
  const outline = Rect.fromLTRB(-4, 0, 45, 46);
  Future<PaintedPixels> drawn(WidgetTester tester, Widget part) async {
    useStageScreen(tester);
    await tester.pumpWidget(
      MotionStage(
        motion: false,
        room: const BoxConstraints(maxWidth: 300),
        child: part,
      ),
    );
    return stagePixels(tester);
  }

  testWidgets('the outline of the cover in a row is a typed frame, with other '
      'dashes in each row', (tester) async {
    for (final (row, (top, foot)) in [
      (0, ('- - -', '   - ')),
      (3, (' ----', ' -  -')),
      (8, ('---- ', ' -   ')),
    ]) {
      final pixels = await drawn(tester, RowShimmer(seed: row));
      for (final (dashes, y) in [(top, 5.0), (foot, 41.0)]) {
        final printed = [
          for (var i = 0; i < 5; i++)
            pixels
                    .coloursIn(
                      onStage(
                        Rect.fromCenter(
                          center: Offset(9 + 5.5 * i, y),
                          width: 2,
                          height: 6,
                        ),
                      ),
                    )
                    .any(isInk)
                ? '-'
                : ' ',
        ];
        expect(printed.join(), dashes, reason: 'row $row at $y');
      }
    }

    final row = await drawn(tester, const RowShimmer());
    final frame = await drawn(
      tester,
      const CustomPaint(painter: _LoadingFrame()),
    );
    expect(
      listEquals(
        row.bytesIn(onStage(outline)),
        frame.bytesIn(onStage(outline)),
      ),
      isTrue,
    );
  });
}

void _groupTests() {
  testWidgets('a place that a group gets later is printed at the same phase as '
      'the first', (tester) async {
    useStageScreen(tester);
    const first = Rect.fromLTWH(0, 0, 300, 46);
    final second = first.translate(0, 46);
    Future<void> pump({required int rows}) => tester.pumpWidget(
      MotionStage(
        room: const BoxConstraints(maxWidth: 300),
        child: ShimmerGroup(
          child: Column(
            children: [for (var i = 0; i < rows; i++) const RowShimmer()],
          ),
        ),
      ),
    );

    await pump(rows: 1);
    await runFor(tester, const Duration(milliseconds: 700));
    await pump(rows: 2);
    for (final further in const [Duration.zero, Duration(milliseconds: 600)]) {
      await tester.pump(further);
      final pixels = await stagePixels(tester);
      expect(pixels.coloursIn(onStage(first)).any(isInk), isTrue);
      expect(
        listEquals(
          pixels.bytesIn(onStage(first)),
          pixels.bytesIn(onStage(second)),
        ),
        isTrue,
        reason: '$further after the second place appeared',
      );
    }

    await pump(rows: 0);
    await expectNoMoreFrames(tester);
  });

  const row = Rect.fromLTWH(0, 0, 300, 46);
  Future<Uint8List> printed(WidgetTester tester) async {
    final pixels = await stagePixels(tester);
    expect(pixels.coloursIn(onStage(row)).any(isInk), isTrue);
    return pixels.bytesIn(onStage(row));
  }

  testWidgets('a place in a group holds its picture while its own ticker mode '
      'is off, and goes on from there', (tester) async {
    useStageScreen(tester);
    Future<void> pump({required bool ticking, Key? key}) => tester.pumpWidget(
      MotionStage(
        key: key,
        room: const BoxConstraints(maxWidth: 300),
        child: ShimmerGroup(
          child: TickerMode(enabled: ticking, child: const RowShimmer()),
        ),
      ),
    );

    await pump(ticking: true);
    await runFor(tester, const Duration(milliseconds: 700));
    await pump(ticking: false);
    await expectNoMoreFrames(tester);
    final held = await printed(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(listEquals(await printed(tester), held), isTrue);

    await pump(ticking: true);
    await runFor(tester, const Duration(milliseconds: 600));
    final resumed = await printed(tester);
    expect(listEquals(resumed, held), isFalse);

    await pump(ticking: true, key: UniqueKey());
    await runFor(tester, const Duration(milliseconds: 1300));
    expect(listEquals(await printed(tester), resumed), isTrue);
  });

  testWidgets('a place in a group stands as at time zero where a nearer value '
      'does not allow motion', (tester) async {
    useStageScreen(tester);
    Future<void> pump({required bool allowed}) => tester.pumpWidget(
      MotionStage(
        room: const BoxConstraints(maxWidth: 300),
        child: ShimmerGroup(
          child: OsmlMotion(allowed: allowed, child: const RowShimmer()),
        ),
      ),
    );

    await pump(allowed: true);
    final atZero = await printed(tester);
    await runFor(tester, const Duration(milliseconds: 700));
    expect(listEquals(await printed(tester), atZero), isFalse);

    await pump(allowed: false);
    await expectNoMoreFrames(tester);
    expect(listEquals(await printed(tester), atZero), isTrue);
  });
}
