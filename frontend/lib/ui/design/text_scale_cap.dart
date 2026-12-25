import 'package:flutter/widgets.dart';

const _cap = 1.3;

/// How many times its plain size a text has at [context]. What is drawn beside
/// text grows with it. The size of a text itself goes through the [TextScaler],
/// with which a system may let large letters grow less.
double textScaleOf(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(1);

/// Holds the text scale below it to at most 130%; a smaller scale applies
/// unchanged. Every primitive that draws text wraps it in this.
class OsmlTextScaleCap extends StatelessWidget {
  const OsmlTextScaleCap({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MediaQuery.withClampedTextScaling(maxScaleFactor: _cap, child: child);
}
