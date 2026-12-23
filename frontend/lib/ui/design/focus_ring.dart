import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

const _width = 2.0;

/// Whether the keyboard focus is shown: not since the last touch, until a key
/// is used.
bool get isFocusShown =>
    FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

/// A line of [OsmlColor.firstInk] around [child], over it, while [isShown]. It
/// moves nothing.
class FocusRing extends StatelessWidget {
  const FocusRing({
    super.key,
    required this.isShown,
    this.outside = 0,
    required this.child,
  });

  final bool isShown;

  /// How far the outer edge of the line is outside [child]. At 0 the line runs
  /// along the inner edge.
  final double outside;

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      border: isShown
          ? Border.all(
              color: context.osml.color(.firstInk),
              width: _width,
              strokeAlign: BorderSide.strokeAlignInside + 2 * outside / _width,
            )
          : null,
    ),
    child: child,
  );
}
