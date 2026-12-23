import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tick_box.dart';

import 'row_ground.dart';

/// Where the rule below a row lies in it.
typedef RowRulePlace = ({double left, double right, double bottom});

/// A row on its ground, with a rule below it where it has one.
class RowFrame extends StatelessWidget {
  const RowFrame({
    super.key,
    required this.isPressed,
    required this.emphasis,
    required this.groundInsets,
    required this.seed,
    required this.minHeight,
    required this.rule,
    required this.child,
  });

  final bool isPressed;
  final RowEmphasis emphasis;
  final EdgeInsets groundInsets;

  /// Picks the marks of the row, so that rows are not drawn alike.
  final int seed;
  final double minHeight;

  /// Null for none.
  final RowRulePlace? rule;
  final Widget child;

  @override
  Widget build(BuildContext context) => PressedGround(
    isPressed: isPressed,
    child: RowGround(
      emphasis: emphasis,
      insets: groundInsets,
      seed: 12 + seed,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Stack(
          fit: StackFit.passthrough,
          clipBehavior: Clip.none,
          children: [
            child,
            if (rule case (:final left, :final right, :final bottom))
              Positioned(
                left: left,
                right: right,
                bottom: bottom,
                child: Rule(seed: seed),
              ),
          ],
        ),
      ),
    ),
  );
}

/// A part of a row that only shows something. The row speaks for it, and it
/// fades where nothing in the row can play, or where it cannot be picked.
class RowPart extends StatelessWidget {
  const RowPart({
    super.key,
    required this.canPlay,
    required this.tickBox,
    required this.child,
  });

  final bool canPlay;
  final TickBoxLook? tickBox;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Opacity(
      opacity: canPlay && tickBox != .unpickable ? 1 : 0.5,
      child: child,
    ),
  );
}

/// The box at the start of a row while the user picks. The row takes its press
/// and speaks for it.
class RowTickBox extends StatelessWidget {
  const RowTickBox(this.look, {super.key, required this.label});

  final TickBoxLook look;

  /// What is picked with it.
  final String label;

  static double widthAt(BuildContext context) => 40 * textScaleOf(context);

  @override
  Widget build(BuildContext context) => SizedBox(
    width: widthAt(context),
    child: Align(
      alignment: Alignment.centerLeft,
      heightFactor: 1,
      child: Sign(look.sign, label: label, weight: look.weight, ink: look.ink),
    ),
  );
}
