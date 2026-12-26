import 'package:flutter/widgets.dart';

import 'ink_marks.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// How a sheet of paper lies over the page: how far its shadow is moved down
/// and blurred, and how far its hatched print is moved right and down.
typedef SheetLift = ({double drop, double blur, double slip});

/// Paints what shows of a loose [sheet] past its edges, before the paper
/// itself: a soft [shadow], and a hatched print in [hatchInk] out of register.
/// Between the two lies the [furtherPrint], of '\', where there is one.
void paintUnderSheet(
  Canvas canvas,
  Rect sheet, {
  required SheetLift lift,
  required Color shadow,
  required Color hatchInk,
  ({double slip, Color ink})? furtherPrint,
}) {
  canvas.drawRect(
    sheet.inflate(4).translate(0, lift.drop),
    Paint()
      ..color = shadow
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, lift.blur),
  );
  if (furtherPrint case (:final slip, :final ink)?) {
    paintHatchUnder(
      canvas,
      sheet,
      slip: Offset(slip, slip),
      ink: ink,
      character: r'\',
    );
  }
  paintHatchUnder(
    canvas,
    sheet,
    slip: Offset(lift.slip, lift.slip),
    ink: hatchInk,
  );
}

/// Paints the hatched print of [character] in [ink] that shows where [sheet],
/// moved by [slip], reaches past the paper, before the paper itself.
void paintHatchUnder(
  Canvas canvas,
  Rect sheet, {
  required Offset slip,
  required Color ink,
  String character = '/',
}) {
  final print = sheet.shift(slip);
  canvas
    ..save()
    ..clipRect(print);
  InkMarks(canvas, weight: FontWeight.w700)
    ..strikeScreen(
      character,
      // Down to the row whose marks only reach into the print.
      Rect.fromLTRB(print.left, print.top + 2, print.right, print.bottom + 9),
      ink: ink,
      // A mark this far inside the sheet lies wholly under the paper.
      hidden: sheet.deflate(12),
    )
    ..dispose();
  canvas.restore();
}
