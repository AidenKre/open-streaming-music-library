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

/// A [FocusRing] around what [builder] gives, for the nearest [Focus] above it.
/// It shows while the keyboard focus is shown and is on that [Focus] itself,
/// not on a part inside.
class KeyboardFocusRing extends StatefulWidget {
  const KeyboardFocusRing({super.key, this.outside = 0, required this.builder});

  /// As [FocusRing.outside].
  final double outside;

  /// Gets the node of that [Focus], and runs again when the focus moves into it
  /// or out of it and when [isFocusShown] changes.
  final Widget Function(BuildContext context, FocusNode focus) builder;

  @override
  State<KeyboardFocusRing> createState() => _KeyboardFocusRingState();
}

class _KeyboardFocusRingState extends State<KeyboardFocusRing> {
  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    super.dispose();
  }

  void _highlightModeChanged(FocusHighlightMode _) => setState(() {});

  @override
  Widget build(BuildContext context) {
    final focus = Focus.of(context);
    return FocusRing(
      // A node that was just disabled has the focus until the next frame.
      isShown: isFocusShown && focus.canRequestFocus && focus.hasPrimaryFocus,
      outside: widget.outside,
      child: widget.builder(context, focus),
    );
  }
}
