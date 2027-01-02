import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import 'row_action.dart';

/// How the '...' of a row is drawn.
enum RowMoreLook {
  /// In a frame, on a compact layout, and beside small actions.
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
    required this.target,
    required Size? frame,
    required int seed,
  }) : _sign = sign,
       _weight = weight,
       _frame = frame,
       _seed = seed;

  final OsmlSign _sign;
  final SignWeight _weight;

  /// How large the place is that takes a press.
  final Size target;

  final Size? _frame;

  /// Picks the marks of the frame.
  final int _seed;
}

/// The '...' of a row, which opens its menu. A screen reader finds a button
/// named 'More'.
class RowMoreButton extends StatelessWidget {
  const RowMoreButton({super.key, required this.look, required this.onTap});

  final RowMoreLook look;

  /// Is given where the button stands on the screen.
  final ValueChanged<Rect> onTap;

  @override
  Widget build(BuildContext context) {
    final scale = textScaleOf(context);
    final Size(:width, :height) = look.target;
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
        onTap: () => onTap(menuAnchorOf(context)),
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

/// The x at the end of a row, which takes its item out of the list, with the
/// gap before it. A screen reader finds a button named 'Remove' and the
/// [title].
class RowRemoveButton extends StatelessWidget {
  const RowRemoveButton({super.key, required this.title, required this.onTap});

  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: SizedBox.square(
      dimension: 44,
      child: Pressable(
        onTap: onTap,
        builder: (_, states) => Semantics(
          button: true,
          child: Center(
            child: PressedGround(
              isPressed: states.contains(WidgetState.pressed),
              child: Sign(
                .close,
                label: 'Remove $title',
                size: .small,
                ink: .textMuted,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// '...' at the end of a row, [gap] pixels after what is before it. While it is
/// not shown its room stays, so that nothing moves when it comes.
class RowMoreSlot extends StatelessWidget {
  const RowMoreSlot({
    super.key,
    required this.look,
    required this.gap,
    required this.isShown,
    required this.onTap,
  });

  /// In a row with a cover, and in every compact one.
  const RowMoreSlot.besideCover({
    super.key,
    required bool isWide,
    required this.isShown,
    required this.onTap,
  }) : look = isWide ? RowMoreLook.framedWide : RowMoreLook.framed,
       gap = isWide ? 8 : 4;

  final RowMoreLook look;
  final double gap;
  final bool isShown;
  final ValueChanged<Rect> onTap;

  @override
  Widget build(BuildContext context) => Visibility(
    visible: isShown,
    maintainSize: true,
    maintainState: true,
    maintainAnimation: true,
    child: Padding(
      padding: EdgeInsets.only(left: gap),
      child: RowMoreButton(look: look, onTap: onTap),
    ),
  );
}

/// The [actions] of a row side by side or, on a small cover, below each other,
/// each in a frame, with a gap between two of them and [gapBefore] before the
/// first. Hidden ones take no room, and where there is too little they shrink.
class RowActionButtons extends StatelessWidget {
  /// [isSmall] is for a row in which they may cover what it says: each then
  /// lies on paper of its own.
  const RowActionButtons(
    this.actions, {
    super.key,
    required this.isShown,
    required this.isSmall,
    this.gapBefore,
  }) : _slip = _SlipSize.inRow,
       _isStacked = false;

  /// Small ones that lie on a cover, without a gap before the first.
  const RowActionButtons.onCover(
    this.actions, {
    super.key,
    required this.isShown,
  }) : isSmall = true,
       gapBefore = 0,
       _slip = _SlipSize.onCover,
       _isStacked = false;

  /// Those that lie on a small cover, below each other.
  const RowActionButtons.stackedOnCover(
    this.actions, {
    super.key,
    required this.isShown,
  }) : isSmall = true,
       gapBefore = 0,
       _slip = _SlipSize.onCover,
       _isStacked = true;

  final List<RowAction> actions;
  final bool isShown;
  final bool isSmall;

  /// Before the first of them; null for as much as there is between two.
  final double? gapBefore;

  /// How high small ones in a row are.
  static final double smallHeight = _SlipSize.inRow.height;

  /// How high those on a cover are.
  static final double heightOnCover = _SlipSize.onCover.height;

  /// How high [count] of them below each other are.
  static double heightStackedOnCover(int count) =>
      count * (_SlipSize.onCover.height + _SlipSize.onCover.gap) -
      _SlipSize.onCover.gap;

  /// How large each is where they are small.
  final _SlipSize _slip;
  final bool _isStacked;

  /// How wide [actions] that are not small are at [context], on a page with
  /// [layout], where they need not shrink.
  static double widthAt(
    BuildContext context,
    OsmlLayout layout,
    List<RowAction> actions,
  ) => [
    for (final action in actions)
      context.osml.space(.sm) + _button(action).widthAt(context, layout),
  ].fold(0, (width, next) => width + next);

  @override
  Widget build(BuildContext context) {
    final gap = isSmall ? _slip.gap : context.osml.space(.sm);
    return Visibility(
      visible: isShown,
      maintainState: true,
      child: Padding(
        padding: EdgeInsets.only(left: gapBefore ?? gap),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Flex(
            direction: _isStacked ? Axis.vertical : Axis.horizontal,
            mainAxisSize: MainAxisSize.min,
            spacing: gap,
            children: [
              for (final action in actions)
                isSmall ? _Slip(action, _slip) : _framed(action),
            ],
          ),
        ),
      ),
    );
  }

  Widget _framed(RowAction action) =>
      SizedBox(height: 44, child: _button(action));

  static Button _button(RowAction action) => Button(
    label: action.label,
    sign: action.sign,
    size: .low,
    enabled: action.enabled,
    onTap: action.onTap,
  );
}

enum _SlipSize {
  inRow(height: 30, side: 9, gap: 6),
  onCover(height: 28, side: 6, gap: 4);

  const _SlipSize({
    required this.height,
    required this.side,
    required this.gap,
  });

  final double height;

  /// The room at each side of the letters.
  final double side;

  /// Between two slips.
  final double gap;
}

/// An action in small letters on a slip of paper.
class _Slip extends StatelessWidget {
  const _Slip(this.action, this.size);

  final RowAction action;
  final _SlipSize size;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final RowAction(:label, :sign, :enabled, :onTap) = action;
    return SizedBox(
      height: size.height,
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
                padding: EdgeInsets.symmetric(horizontal: size.side),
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
