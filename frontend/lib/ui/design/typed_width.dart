import 'package:flutter/widgets.dart';

/// How wide [span] is typed in one line at [context], in parts of a pixel too.
/// A [Text] of it takes whole pixels, so up to one more.
double typedWidth(BuildContext context, TextSpan span) {
  final painter = TextPainter(
    text: span,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  // The width of the painter itself is rounded up. Without text there may be no
  // line.
  final width = painter.computeLineMetrics().firstOrNull?.width ?? 0;
  painter.dispose();
  return width;
}

/// How many lines [span] takes at [context] within [maxWidth], at most
/// [maxLines], and how high they are together.
({int count, double height}) typedLines(
  BuildContext context,
  TextSpan span, {
  required double maxWidth,
  required int maxLines,
}) {
  final painter = TextPainter(
    text: span,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: maxLines,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth);
  final lines = (
    count: painter.computeLineMetrics().length,
    height: painter.height,
  );
  painter.dispose();
  return lines;
}
