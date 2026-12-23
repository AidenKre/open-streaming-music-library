import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/shrinking_sides.dart';

import 'print_piece.dart';

final _sides = find.byType(ShrinkingSides);

/// Ten squares that go on in more lines where there is no room for them.
final _child = Wrap(
  children: [for (var i = 0; i < 10; i++) const SizedBox.square(dimension: 10)],
);

Rect _childIn(WidgetTester tester) =>
    tester.getRect(find.byType(Wrap)).shift(-tester.getTopLeft(_sides));

void main() {
  _roomTests();
  _measuredTests();
  _leastWidthTests();
}

void _roomTests() {
  testWidgets('the sides shrink to 6 pixels before the child breaks its lines, '
      'and are as wide as asked again with more room', (tester) async {
    for (final (room, widest, size, child) in const [
      (200.0, 15.0, Size(130, 10), Rect.fromLTWH(15, 0, 100, 10)),
      (120.0, 15.0, Size(120, 10), Rect.fromLTWH(10, 0, 100, 10)),
      (112.0, 15.0, Size(112, 10), Rect.fromLTWH(6, 0, 100, 10)),
      (72.0, 15.0, Size(72, 20), Rect.fromLTWH(6, 0, 60, 20)),
      (200.0, 15.0, Size(130, 10), Rect.fromLTWH(15, 0, 100, 10)),
      (200.0, 4.0, Size(108, 10), Rect.fromLTWH(4, 0, 100, 10)),
      (100.0, 0.0, Size(100, 10), Rect.fromLTWH(0, 0, 100, 10)),
    ]) {
      await pumpPiece(
        tester,
        ShrinkingSides(widest: widest, child: _child),
        width: room,
      );

      final reason = 'sides of $widest in $room';
      expect(
        tester.getRect(_sides).size,
        within(distance: 0.01, from: size),
        reason: reason,
      );
      expect(
        _childIn(tester),
        rectMoreOrLessEquals(child, epsilon: 0.01),
        reason: reason,
      );
    }
  });
}

void _measuredTests() {
  testWidgets('a parent that measures it first gets the size it will have', (
    tester,
  ) async {
    const sides = 15.0;
    final box = ShrinkingSides(widest: sides, child: _child);
    await pumpPiece(tester, box);
    final render = tester.renderObject<RenderBox>(_sides);

    expect(render.getMaxIntrinsicWidth(double.infinity), 130);
    expect(render.getMinIntrinsicWidth(double.infinity), 22);
    for (final room in [200.0, 120.0, 72.0]) {
      final measured = render.getDryLayout(BoxConstraints(maxWidth: room));
      expect(render.getMinIntrinsicHeight(room), measured.height);
      expect(render.getMaxIntrinsicHeight(room), measured.height);

      await pumpPiece(tester, box, width: room);
      expect(tester.getSize(_sides), measured, reason: 'in $room');
    }
  });
}

void _leastWidthTests() {
  testWidgets('a parent learns the least width at which the child keeps its '
      'line whole', (tester) async {
    for (final (widest, least) in [(15.0, 132.0), (4.0, 128.0), (0.0, 120.0)]) {
      final part = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: ShrinkingSides(widest: widest, child: _child),
      );
      await pumpPiece(tester, part);
      final offered = leastUnbrokenWidthOf(
        tester.renderObject(find.byWidget(part)),
      );
      expect(offered, closeTo(least, 0.01), reason: 'sides of $widest');

      for (final (width, height) in [(offered, 10.0), (offered - 1, 20.0)]) {
        await pumpPiece(tester, part, width: width);
        expect(
          _childIn(tester).height,
          height,
          reason: 'sides of $widest in $width',
        );
      }
    }
  });
}
