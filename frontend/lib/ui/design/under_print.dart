import 'package:flutter/widgets.dart';

import 'ink_marks.dart';

/// How a sheet of paper lies over the page: how far its shadow is moved down
/// and blurred, and how far its hatched print is moved right and down.
typedef SheetLift = ({double drop, double blur, double slip});

/// Paints what shows of a loose [sheet] past its edges, before the paper
/// itself: a soft [shadow], and a hatched print in [hatchInk] out of register.
void paintUnderSheet(
  Canvas canvas,
  Rect sheet, {
  required SheetLift lift,
  required Color shadow,
  required Color hatchInk,
}) {
  canvas.drawRect(
    sheet.inflate(4).translate(0, lift.drop),
    Paint()
      ..color = shadow
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, lift.blur),
  );

  final print = sheet.translate(lift.slip, lift.slip);
  canvas
    ..save()
    ..clipRect(print);
  InkMarks(canvas, weight: FontWeight.w700)
    ..strikeScreen(
      '/',
      // Down to the row whose marks only reach into the print.
      Rect.fromLTRB(print.left, print.top + 2, print.right, print.bottom + 9),
      ink: hatchInk,
      // A mark this far inside the sheet lies wholly under the paper.
      hidden: sheet.deflate(12),
    )
    ..dispose();
  canvas.restore();
}
