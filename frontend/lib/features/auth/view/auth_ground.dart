import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/view/wandering_patches.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_ground.dart';
import 'package:frontend/ui/design/rain_layer.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The paper and the rain, with [child] over them. The child is at least as
/// high as the window, and scrolls where the keyboard, large text or a small
/// window leaves it too little height.
class AuthGround extends StatelessWidget {
  const AuthGround({
    super.key,
    required this.isRaining,
    required this.hasPatches,
    required this.child,
  });

  final bool isRaining;

  /// Whether the wandering patches stand behind [child].
  final bool hasPatches;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return OsmlLayoutBuilder(
      builder: (context, layout) => Stack(
        fit: StackFit.expand,
        children: [
          const PageGround(),
          RainLayer(
            isFalling: isRaining,
            firstInk: color(.firstInk),
            secondInk: color(.secondInk),
            background: color(.background),
          ),
          if (hasPatches) WanderingPatches(isWide: layout.atLeast(.wide)),
          // Text needs a style of its own where no Material is above.
          DefaultTextStyle(
            style: context.osml.type(.body).copyWith(color: color(.text)),
            child: _Scrolling(child: child),
          ),
        ],
      ),
    );
  }
}

class _Scrolling extends StatelessWidget {
  const _Scrolling({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final bottom = math.max(keyboard, safe.bottom);
    return LayoutBuilder(
      builder: (context, room) => SingleChildScrollView(
        padding: EdgeInsets.only(top: safe.top, bottom: bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, room.maxHeight - safe.top - bottom),
          ),
          child: OsmlTextScaleCap(child: child),
        ),
      ),
    );
  }
}
