import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

const _tapOpacity = 0.26;

/// The ground under [child], with [OsmlColor.tap] showing through it while it
/// is pressed.
class PressedGround extends StatelessWidget {
  const PressedGround({
    super.key,
    required this.isPressed,
    this.shape = BoxShape.rectangle,
    required this.child,
  });

  final bool isPressed;
  final BoxShape shape;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      shape: shape,
      color: isPressed
          ? context.osml.color(.tap).withValues(alpha: _tapOpacity)
          : null,
    ),
    child: child,
  );
}
