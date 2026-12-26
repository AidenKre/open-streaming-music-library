import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The [child] of a bar of the frame clear of [insets], with no inset left for
/// it to keep clear of, and its text held to the cap.
class FrameInsets extends StatelessWidget {
  const FrameInsets({super.key, required this.insets, required this.child});

  final EdgeInsets insets;
  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery.removePadding(
    context: context,
    removeLeft: true,
    removeTop: true,
    removeRight: true,
    removeBottom: true,
    child: Padding(
      padding: insets,
      child: OsmlTextScaleCap(child: child),
    ),
  );
}
