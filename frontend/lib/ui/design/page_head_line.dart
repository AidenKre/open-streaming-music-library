import 'package:flutter/widgets.dart';

import 'button.dart';
import 'page_spec.dart';
import 'text_scale_cap.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The room of a line of a page's head: 2 pixels more above and below than a
/// button in it needs.
const headLineRoom = BoxConstraints(minHeight: 48);

/// The room between the button that leaves a page and the title after it on
/// compact, besides that between any two parts.
const exitToTitle = EdgeInsets.only(left: 28);

/// Holds [child] in the middle of a line of a page's head.
class InHeadLine extends StatelessWidget {
  const InHeadLine({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: headLineRoom,
    child: Center(widthFactor: 1, heightFactor: 1, child: child),
  );
}

/// The button that leaves a page, in a line of its head.
class PageExitButton extends StatelessWidget {
  const PageExitButton(
    this.exit, {
    super.key,
    this.isWide = false,
    required this.onTap,
  });

  final PageExit exit;

  /// Whether it is on a wide layout, where it stands out more and has more room
  /// at its sides.
  final bool isWide;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InHeadLine(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: isWide ? 104 * textScaleOf(context) : 0,
      ),
      child: Button(
        label: exit.label,
        kind: isWide ? .firstInk : .quiet,
        sign: exit.sign,
        onTap: onTap,
      ),
    ),
  );
}
