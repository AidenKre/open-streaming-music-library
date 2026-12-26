import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/painted_pixels.dart';

/// The bare background of a theme with [children] on it, as on a page.
class PrintStage extends StatelessWidget {
  const PrintStage({
    super.key,
    this.tokens = OsmlTokens.dark,
    required this.children,
  });

  final OsmlTokens tokens;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => OsmlTheme(
    tokens: tokens,
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: DefaultTextStyle(
        style: tokens.type(.body).copyWith(color: tokens.color(.text)),
        child: RepaintBoundary(
          child: ColoredBox(
            color: tokens.color(.background),
            child: Stack(children: children),
          ),
        ),
      ),
    ),
  );
}

/// Makes the screen [size] logical pixels large until the end of the test.
void useScreen(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double pixelRatio = 2,
}) {
  tester.view.devicePixelRatio = pixelRatio;
  tester.view.physicalSize = size * pixelRatio;
  addTearDown(tester.view.reset);
}

/// The pixels of the [PrintStage] on the screen.
Future<PaintedPixels> stagePixels(WidgetTester tester) =>
    PaintedPixels.of(tester, find.byType(PrintStage));

/// Whether [color] is the blue plate or ink, also where the mauve one lies
/// under it.
bool isBlue(Color color) => color.b - color.r > 0.16;

/// Whether [color] is the mauve plate or ink alone.
bool isMauve(Color color) => color.r - color.g > 0.1 && !isBlue(color);
