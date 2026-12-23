import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'field_selection.dart';

final _fingers = {...PointerDeviceKind.values}..remove(PointerDeviceKind.mouse);

/// A part of a field that hands each press on it to [selection], by the pointer
/// it comes from. A finger that moves is left to what scrolls.
class FieldPressArea extends StatelessWidget {
  const FieldPressArea({
    super.key,
    required this.selection,
    required this.enabled,
    this.child,
  });

  final FieldSelection selection;
  final bool enabled;
  final Widget? child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: enabled ? SystemMouseCursors.text : SystemMouseCursors.basic,
    child: RawGestureDetector(
      behavior: .opaque,
      excludeFromSemantics: true,
      gestures: enabled ? _gestures : const {},
      child: child,
    ),
  );

  Map<Type, GestureRecognizerFactory> get _gestures => {
    TapAndPanGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<TapAndPanGestureRecognizer>(
          () => TapAndPanGestureRecognizer(
            supportedDevices: const {PointerDeviceKind.mouse},
          ),
          (mouse) => mouse
            ..dragStartBehavior = .down
            ..onTapDown = ((press) => selection.pressWithMouse(
              press.globalPosition,
              count: press.consecutiveTapCount,
            ))
            ..onDragUpdate = ((drag) => selection.dragWithMouse(
              drag.globalPosition - drag.offsetFromOrigin,
              drag.globalPosition,
              count: drag.consecutiveTapCount,
            )),
        ),
    TapGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
          TapGestureRecognizer.new,
          (secondary) =>
              secondary.onSecondaryTapUp = (press) =>
                  selection.rightClick(press.globalPosition),
        ),
    // Counts the taps. It takes no drag that something else wants.
    TapAndHorizontalDragGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<
          TapAndHorizontalDragGestureRecognizer
        >(
          () =>
              TapAndHorizontalDragGestureRecognizer(supportedDevices: _fingers),
          (finger) => finger
            ..eagerVictoryOnDrag = false
            ..onTapUp = (tap) => selection.tapWithFinger(
              tap.globalPosition,
              count: tap.consecutiveTapCount,
            ),
        ),
    LongPressGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(supportedDevices: _fingers),
          (finger) =>
              finger.onLongPressStart = (press) =>
                  selection.longPress(press.globalPosition),
        ),
  };
}
