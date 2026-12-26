import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tape.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

bool _red(int red, int green, int blue) => red > 30;
bool _mark(int red, int green, int blue) => red > 90;
bool _blue(int red, int green, int blue) => blue > 30;

const _cover = SizedBox.square(dimension: 160);
const _sheet = SizedBox(width: 300, height: 200);

/// Pumps [taped] on black, in red tape or, as the first ink, in blue.
Future<Painting> _paint(WidgetTester tester, Widget taped) async {
  await pumpPiece(tester, taped, tokens: plainInks);
  return paintingOf(tester);
}

void main() {
  setUpAll(loadAppFonts);

  _coverTests();
  _loadingCoverTests();
  _emptyPlaceTests();
  _sheetTests();
  _sheetTopTests();
  _bottomTests();
  _childTests();
  _updateTests();
}

void _coverTests() {
  testWidgets('the strip on a cover is 40% of its width and at most 64 pixels '
      'long, over the middle of the top edge', (tester) async {
    for (final (size, length) in [
      (100.0, 40.0),
      (160.0, 64.0),
      (320.0, 64.0),
    ]) {
      for (final seed in [0, 5]) {
        final painting = await _paint(
          tester,
          Tape.onCover(
            seed: seed,
            child: SizedBox.square(dimension: size),
          ),
        );

        final strip = painting.boundsOf(_red)!;
        final reason = '$size, seed $seed';
        expect(strip.width, closeTo(length, 5), reason: reason);
        expect(
          strip.center.dx,
          closeTo(size / 2, size * 0.15 + 1),
          reason: reason,
        );
        expect(strip.center.dy, closeTo(-1, 1.5), reason: reason);
        expect(strip.height, inInclusiveRange(14, 23), reason: reason);
      }
    }
  });

  testWidgets('one seed tapes covers alike, another one differently', (
    tester,
  ) async {
    Future<Painting> paint(int seed) async {
      await tester.pumpWidget(const SizedBox());
      return _paint(tester, Tape.onCover(seed: seed, child: _cover));
    }

    final first = await paint(3);

    expect((await paint(3)).looksLike(first), isTrue);
    expect((await paint(4)).looksLike(first), isFalse);
  });

  testWidgets('the strip carries a row of marks', (tester) async {
    final painting = await _paint(tester, const Tape.onCover(child: _cover));

    final strip = painting.boundsOf(_red)!;
    final marks = painting.boundsOf(_mark);
    expect(marks, isNotNull);
    expect(marks!.width, closeTo(54, 3));
    expect(marks.center.dx, closeTo(strip.center.dx, 1.5));
    expect(marks.center.dy, closeTo(strip.center.dy, 1.5));
  });
}

/// How many degrees the strip of [painting] falls to the right, measured
/// between two places [aside] from its middle.
double _tiltOf(Painting painting, {required double aside}) {
  final middle = painting.boundsOf(_red)!.center;
  double heightAt(double x) => painting
      .boundsOf(_red, within: Rect.fromLTWH(x - 5, middle.dy - 40, 10, 80))!
      .center
      .dy;
  final fall = heightAt(middle.dx + aside) - heightAt(middle.dx - aside);
  return math.atan2(fall, 2 * aside) * 180 / math.pi;
}

void _loadingCoverTests() {
  testWidgets('the strip on a cover that loads is 40% of its width, in the '
      'middle of the top edge, and each seed turns it by 1.5 degrees more', (
    tester,
  ) async {
    for (final (seed, degrees) in [
      -3.0,
      -1.5,
      0.0,
      1.5,
      3.0,
      4.5,
      6.0,
    ].indexed) {
      for (final size in [102.0, 150.0, 460.0]) {
        final painting = await _paint(
          tester,
          Tape.onLoadingCover(
            seed: seed,
            child: SizedBox.square(dimension: size),
          ),
        );

        final strip = painting.boundsOf(_red)!;
        final reason = '$size, seed $seed';
        expect(strip.center.dx, closeTo(size / 2, 1.5), reason: reason);
        expect(strip.center.dy, closeTo(-1, 1.5), reason: reason);
        expect(strip.width, closeTo(0.4 * size, 3), reason: reason);
        // Only a long strip shows its tilt to half a degree.
        if (size < 460) continue;
        expect(
          _tiltOf(painting, aside: 75),
          closeTo(degrees, 0.6),
          reason: reason,
        );
      }
    }
  });
}

void _emptyPlaceTests() {
  testWidgets('the strip on a place without its cover is 42% of its width and '
      'at most 72 pixels long, in the middle of the top edge, and rises to the '
      'right', (tester) async {
    for (final (size, length) in [
      (100.0, 42.0),
      (132.0, 55.4),
      (200.0, 72.0),
      (320.0, 72.0),
    ]) {
      final painting = await _paint(
        tester,
        Tape.onEmptyPlace(child: SizedBox.square(dimension: size)),
      );

      final strip = painting.boundsOf(_red)!;
      final reason = 'on $size pixels';
      expect(strip.width, closeTo(length, 2.5), reason: reason);
      expect(strip.center.dx, closeTo(size / 2, 1.5), reason: reason);
      expect(strip.center.dy, closeTo(-1, 1.5), reason: reason);
      // 15 pixels high, turned by 3 degrees.
      expect(strip.height, closeTo(15 + length * 0.052, 2.5), reason: reason);
      double topAt(double x) => painting
          .boundsOf(_red, within: Rect.fromLTWH(x - 5, -30, 10, 60))!
          .top;
      expect(
        topAt(strip.left + 8),
        greaterThan(topAt(strip.right - 8)),
        reason: reason,
      );
    }
  });
}

void _sheetTests() {
  testWidgets('the strips on a sheet cross its two upper corners', (
    tester,
  ) async {
    final painting = await _paint(tester, const Tape.onSheet(child: _sheet));

    // Strips of 70 by 15 pixels round (14, 6) and (286, 6), turned by -38 and
    // 36 degrees.
    final strips = painting.boundsOf(_red)!;
    expect(strips.left, closeTo(-18, 2.5));
    expect(strips.right, closeTo(318.5, 2.5));
    expect(strips.top, closeTo(-21, 2.5));
    expect(strips.bottom, closeTo(33, 2.5));
    double middleOf(double left, double top) => painting
        .boundsOf(_red, within: Rect.fromLTWH(left, top, 170, 10))!
        .center
        .dx;
    expect(middleOf(-20, -21), greaterThan(middleOf(-20, 23)));
    expect(middleOf(150, -21), lessThan(middleOf(150, 23)));
  });
}

void _sheetTopTests() {
  testWidgets('the strips along the top of a sheet are almost level, each at '
      'its corner', (tester) async {
    for (final (width, inset, length) in [
      (300.0, 34.0, 70.0),
      (439.0, 34.0, 70.0),
      (440.0, 40.0, 80.0),
      (540.0, 40.0, 80.0),
    ]) {
      final painting = await _paint(
        tester,
        Tape.onSheetTop(child: SizedBox(width: width, height: 200)),
      );

      // 15 pixels high, turned by -6 and 5 degrees.
      final half = Rect.fromLTWH(-30, -30, width / 2 + 30, 90);
      final left = painting.boundsOf(_red, within: half)!;
      final right = painting.boundsOf(
        _red,
        within: half.translate(width / 2 + 30, 0),
      )!;
      final reason = 'on $width pixels';
      for (final (strip, center, height) in [
        (left, inset, 15 + length * 0.105),
        (right, width - inset, 15 + length * 0.087),
      ]) {
        expect(strip.center.dx, closeTo(center, 1.5), reason: reason);
        expect(strip.center.dy, closeTo(6, 1.5), reason: reason);
        expect(strip.width, closeTo(length + 1, 2.5), reason: reason);
        expect(strip.height, closeTo(height, 2.5), reason: reason);
      }

      // The left one rises to the right, the right one falls.
      double topAt(double x) => painting
          .boundsOf(_red, within: Rect.fromLTWH(x - 5, -30, 10, 90))!
          .top;
      expect(topAt(inset - 25), greaterThan(topAt(inset + 25)));
      expect(topAt(width - inset - 25), lessThan(topAt(width - inset + 25)));
    }
  });
}

void _bottomTests() {
  testWidgets('a sheet from the bottom is held at both upper corners, a menu '
      'from the bottom at the left one only', (tester) async {
    const leftHalf = Rect.fromLTRB(-60, -60, 150, 60);
    const rightHalf = Rect.fromLTRB(150, -60, 360, 60);
    final sheet = await _paint(tester, const Tape.onBottomSheet(child: _sheet));
    final menu = await _paint(tester, const Tape.onBottomMenu(child: _sheet));

    // Strips of 64 by 15 pixels round (14, 6) and (286, 6), turned by -38 and
    // 36 degrees.
    for (final painting in [sheet, menu]) {
      final left = painting.boundsOf(_red, within: leftHalf)!;
      expect(left.width, closeTo(59.7, 1.8));
      expect(left.height, closeTo(51.2, 1.8));
      expect(left.center.dx, closeTo(14, 1.5));
      expect(left.center.dy, closeTo(6, 1.5));
    }
    final right = sheet.boundsOf(_red, within: rightHalf)!;
    expect(right.width, closeTo(60.6, 1.8));
    expect(right.center.dx, closeTo(286, 1.5));
    expect(right.center.dy, closeTo(6, 1.5));
    expect(menu.boundsOf(_red, within: rightHalf), isNull);
  });
}

void _childTests() {
  testWidgets('taped things are laid out and pressed as without the tape', (
    tester,
  ) async {
    for (final tape in [
      (Widget child) => Tape.onCover(child: child),
      (Widget child) => Tape.onLoadingCover(child: child),
      (Widget child) => Tape.onEmptyPlace(child: child),
      (Widget child) => Tape.onSheet(child: child),
      (Widget child) => Tape.onSheetTop(child: child),
      (Widget child) => Tape.onBottomSheet(child: child),
      (Widget child) => Tape.onBottomMenu(child: child),
    ]) {
      var presses = 0;
      final taped = tape(
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => presses++,
          child: _sheet,
        ),
      );
      await pumpPiece(tester, IntrinsicWidth(child: taped));

      expect(tester.getSize(find.byType(Tape)), const Size(300, 200));
      final box = tester.getRect(find.byType(Tape));
      await tester.tapAt(box.topLeft + const Offset(14, 6));
      await tester.tapAt(box.topCenter + const Offset(0, 3));
      expect(presses, 2);
    }
  });
}

void _updateTests() {
  testWidgets('a strip whose seed changes is painted as a new one is', (
    tester,
  ) async {
    const other = Tape.onCover(seed: 4, child: _cover);
    final before = await _paint(
      tester,
      const Tape.onCover(seed: 3, child: _cover),
    );
    final changed = await _paint(tester, other);

    await tester.pumpWidget(const SizedBox());
    expect(changed.looksLike(await _paint(tester, other)), isTrue);
    expect(changed.looksLike(before), isFalse);
  });

  testWidgets('a strip whose ink changes is painted in the new one', (
    tester,
  ) async {
    for (final (before, after) in const [
      (
        Tape.onCover(child: _cover),
        Tape.onCover(ink: .firstInk, child: _cover),
      ),
      (
        Tape.onLoadingCover(child: _cover),
        Tape.onLoadingCover(ink: .firstInk, child: _cover),
      ),
      (
        Tape.onEmptyPlace(child: _cover),
        Tape.onEmptyPlace(ink: .firstInk, child: _cover),
      ),
      (
        Tape.onSheet(child: _sheet),
        Tape.onSheet(ink: .firstInk, child: _sheet),
      ),
      (
        Tape.onSheetTop(child: _sheet),
        Tape.onSheetTop(ink: .firstInk, child: _sheet),
      ),
      (
        Tape.onBottomSheet(child: _sheet),
        Tape.onBottomSheet(ink: .firstInk, child: _sheet),
      ),
      (
        Tape.onBottomMenu(child: _sheet),
        Tape.onBottomMenu(ink: .firstInk, child: _sheet),
      ),
    ]) {
      final first = await _paint(tester, before);
      expect(first.boundsOf(_red), isNotNull);
      expect(first.boundsOf(_blue), isNull);

      final second = await _paint(tester, after);
      expect(second.boundsOf(_red), isNull);
      expect(second.boundsOf(_blue), isNotNull);
    }
  });
}
