import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'row_action.dart';

/// How the '...' of a row is drawn.
enum RowMoreLook {
  /// In a frame, on a compact layout.
  framed(
    sign: OsmlSign.more,
    weight: SignWeight.heavy,
    target: Size(44, 44),
    frame: Size(40, 32),
    seed: 61,
  ),

  /// In a frame as high as the actions beside it.
  framedWide(
    sign: OsmlSign.more,
    weight: SignWeight.regular,
    target: Size(64, 44),
    frame: Size(64, 36),
    seed: 67,
  ),

  /// Without a frame, for a row that is too low for one.
  bare(
    sign: OsmlSign.moreInRow,
    weight: SignWeight.heavy,
    target: Size(46, 44),
    frame: null,
    seed: 0,
  );

  const RowMoreLook({
    required OsmlSign sign,
    required SignWeight weight,
    required Size target,
    required Size? frame,
    required int seed,
  }) : _sign = sign,
       _weight = weight,
       _target = target,
       _frame = frame,
       _seed = seed;

  final OsmlSign _sign;
  final SignWeight _weight;
  final Size _target;
  final Size? _frame;

  /// Picks the marks of the frame.
  final int _seed;
}

/// The '...' of a row, which opens its menu. A screen reader finds a button
/// named 'More'.
class RowMoreButton extends StatelessWidget {
  const RowMoreButton({super.key, required this.look, required this.onTap});

  final RowMoreLook look;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final Size(:width, :height) = look._target;
    final sign = Sign(
      look._sign,
      label: 'More',
      size: look._frame == null ? .regular : .small,
      weight: look._weight,
    );
    return SizedBox(
      width: look._frame == null ? width * scale : width,
      height: height,
      child: Pressable(
        onTap: onTap,
        builder: (_, states) {
          final isPressed = states.contains(WidgetState.pressed);
          return Semantics(
            button: true,
            child: Center(
              child: switch (look._frame) {
                null => PressedGround(isPressed: isPressed, child: sign),
                final frame => SizedBox.fromSize(
                  size: frame,
                  child: Box(
                    seed: look._seed,
                    child: PressedGround(
                      isPressed: isPressed,
                      child: Center(child: sign),
                    ),
                  ),
                ),
              },
            ),
          );
        },
      ),
    );
  }
}

/// The [actions] of a row side by side, each in a frame and with a gap before
/// it. Hidden ones take no room, and where there is too little they shrink.
class RowActionButtons extends StatelessWidget {
  /// [isSmall] is for a row of one line. Its actions lie on paper of their own,
  /// for they may cover what the row says.
  const RowActionButtons(
    this.actions, {
    super.key,
    required this.isShown,
    required this.isSmall,
  });

  final List<RowAction> actions;
  final bool isShown;
  final bool isSmall;

  @override
  Widget build(BuildContext context) {
    final gap = isSmall ? 6.0 : context.osml.space(.sm);
    return Visibility(
      visible: isShown,
      maintainState: true,
      child: Padding(
        padding: EdgeInsets.only(left: gap),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: gap,
            children: [
              for (final action in actions)
                isSmall ? _Slip(action) : _framed(action),
            ],
          ),
        ),
      ),
    );
  }

  Widget _framed(RowAction action) => SizedBox(
    height: 44,
    child: Button(
      label: action.label,
      sign: action.sign,
      size: .low,
      enabled: action.enabled,
      onTap: action.onTap,
    ),
  );
}

/// An action in small letters on a slip of paper.
class _Slip extends StatelessWidget {
  const _Slip(this.action);

  final RowAction action;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final RowAction(:label, :sign, :enabled, :onTap) = action;
    return SizedBox(
      height: 30,
      child: Pressable(
        enabled: enabled,
        onTap: onTap,
        builder: (_, states) => Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          child: Box(
            filled: true,
            color: enabled ? .borderStrong : .border,
            seed: label.length,
            child: PressedGround(
              isPressed: states.contains(WidgetState.pressed),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    [?sign?.characters, label.toUpperCase()].join(' '),
                    style: osml
                        .type(.label)
                        .copyWith(
                          fontWeight: FontWeight.w600,
                          color: osml.color(enabled ? .text : .textMuted),
                        ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A thing to do that is typed among the words of a row: 'v_ Download'.
class RowLink extends StatelessWidget {
  const RowLink({
    super.key,
    required this.label,
    this.sign,
    required this.onTap,
  }) : assert(label != '', 'A link needs a label.');

  final String label;

  /// Typed before [label], as a letter of it.
  final OsmlSign? sign;
  final VoidCallback onTap;

  /// How a link with this [label] and [sign] is typed.
  static TextSpan spanOf(OsmlTokens osml, String label, OsmlSign? sign) =>
      TextSpan(
        text: [?sign?.characters, label].join(' '),
        style: osml
            .type(.body)
            .copyWith(
              fontWeight: const FontWeight(520),
              color: osml.color(.firstInk),
            ),
      );

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    ringOutside: 4,
    builder: (_, states) => Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: PressedGround(
        isPressed: states.contains(WidgetState.pressed),
        child: Text.rich(
          spanOf(context.osml, label, sign),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ),
  );
}
