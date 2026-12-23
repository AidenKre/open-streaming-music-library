import 'package:flutter/widgets.dart';

const _cap = 1.3;

/// Holds the text scale below it to at most 130%; a smaller scale applies
/// unchanged. Every primitive that draws text wraps it in this.
class OsmlTextScaleCap extends StatelessWidget {
  const OsmlTextScaleCap({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MediaQuery.withClampedTextScaling(maxScaleFactor: _cap, child: child);
}
