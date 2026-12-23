import 'package:flutter/widgets.dart';

import 'box.dart';
import 'button_face.dart';
import 'layout.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';
import 'slab.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// What a [Button] is for, which is how it looks.
enum ButtonKind {
  /// The main action of several, on a [Slab].
  primary(ink: OsmlColor.textInverse),

  /// Any other action, in a typed frame.
  outlined(ink: OsmlColor.text, frame: OsmlColor.borderStrong),

  /// What only leads away, such as the way back or out of a mode: a faint
  /// frame and a muted label.
  quiet(
    ink: OsmlColor.textMuted,
    disabledInk: OsmlColor.borderStrong,
    frame: OsmlColor.border,
  ),

  /// What cannot be undone: frame and label in [OsmlColor.error].
  destructive(ink: OsmlColor.error, frame: OsmlColor.error),

  /// Without a frame, in the first ink, for the end of a line: 'Change  >'.
  textOnly(ink: OsmlColor.firstInk);

  const ButtonKind({
    required OsmlColor ink,
    OsmlColor disabledInk = OsmlColor.textMuted,
    OsmlColor? frame,
  }) : _ink = ink,
       _disabledInk = disabledInk,
       _frame = frame;

  /// What the label is in.
  final OsmlColor _ink;
  final OsmlColor _disabledInk;

  /// What the frame of an enabled one is in; null for none. A disabled one has
  /// a faint frame, but for [textOnly].
  final OsmlColor? _frame;
}

enum ButtonSize {
  regular,

  /// Smaller letters, with the sign in the first ink where the label is in
  /// [OsmlColor.text]. On a wide layout they are a little larger. A
  /// [ButtonKind.textOnly] button, and one that opens a menu, stay as they are.
  small,
}

/// Does one thing when it is pressed: 'PLAY', '[ ] SELECT', 'Change  >'.
///
/// A framed one is 44 pixels high and has 15 pixels beside its label, a small
/// one 12; one that is given a size fills it, with the label in the middle.
/// Where there is less room, the sides shrink to 6 pixels, and then the label
/// goes on in more lines and the button grows. A [ButtonKind.textOnly] button
/// is as wide as its text.
///
/// While it is pressed, [OsmlColor.tap] shows through its ground, and a primary
/// one sinks towards its second print. A disabled one has a label in
/// [OsmlColor.textMuted] and a faint frame, also a primary one; the label of a
/// [ButtonKind.quiet] one, which has that ink at rest, is in
/// [OsmlColor.borderStrong]. A busy one keeps the look of its kind.
///
/// A screen reader finds a button named [label], and a disabled one while it is
/// busy.
class Button extends StatelessWidget {
  const Button({
    super.key,
    required this.label,
    this.kind = ButtonKind.outlined,
    this.size = ButtonSize.regular,
    this.sign,
    this.opensMenu = false,
    this.enabled = true,
    this.isBusy = false,
    required this.onTap,
  }) : assert(label != '', 'A button needs a label.');

  /// What it does, as it is spoken: 'Play next'. It is drawn in capitals, but
  /// as it is written on a [ButtonKind.textOnly] button and on one that opens a
  /// menu.
  final String label;
  final ButtonKind kind;
  final ButtonSize size;

  /// Drawn before the label. The signs that lead to another page,
  /// [OsmlSign.back], [OsmlSign.closeDown] and [OsmlSign.forward], are set like
  /// its letters and two letters away from it, [OsmlSign.forward] after it.
  final OsmlSign? sign;

  /// Whether a press opens a menu. The label is then set as body text, 12
  /// pixels from the left, and [OsmlSign.down] stands at the right end, in the
  /// first ink where the label is in [OsmlColor.text].
  final bool opensMenu;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Whether what it started still goes on. Until then it takes no press and no
  /// focus, and [OsmlSign.pending] stands in the place and the ink of [sign].
  /// Where there is none, it stands before the label: on the side of a framed
  /// button, and past the edge of a [ButtonKind.textOnly] one. The button stays
  /// as large as it was.
  final bool isBusy;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Pressable(
      enabled: enabled && !isBusy,
      onTap: onTap,
      builder: (_, states) => Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: _ButtonGround(
          button: this,
          isPressed: states.contains(WidgetState.pressed),
          child: _isSmall
              ? OsmlLayoutBuilder(
                  builder: (_, layout) => _faceIn(
                    layout.responsive(compact: .small, wide: .smallOnWide),
                  ),
                )
              : _faceIn(_lettering),
        ),
      ),
    ),
  );

  bool get _isSmall => size == .small && !opensMenu && kind != .textOnly;

  bool get _isOnSlab => enabled && kind == .primary;

  ButtonLettering get _lettering {
    if (kind == .textOnly) return .bare;
    return opensMenu ? .menu : .regular;
  }

  Widget _faceIn(ButtonLettering lettering) => ButtonFace(
    label: label,
    sign: sign,
    opensMenu: opensMenu,
    isBusy: isBusy,
    isHeavy: _isOnSlab,
    ink: enabled ? kind._ink : kind._disabledInk,
    lettering: lettering,
  );
}

/// What the label of [button] stands on.
class _ButtonGround extends StatelessWidget {
  const _ButtonGround({
    required this.button,
    required this.isPressed,
    required this.child,
  });

  final Button button;
  final bool isPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ground = PressedGround(isPressed: isPressed, child: child);
    final seed = button.label.length;
    if (button._isOnSlab) {
      // The second print is nearer by as much as the slab sinks, so it stays
      // where it is.
      return Transform.translate(
        offset: isPressed ? const Offset(2, 2) : Offset.zero,
        child: Slab(nearSecondPrint: isPressed, seed: seed, child: ground),
      );
    }
    final hasOwnFrame = button.enabled || button.kind == .textOnly;
    final OsmlColor? frame = hasOwnFrame ? button.kind._frame : .border;
    if (frame == null) return ground;
    return Box(
      color: frame,
      edges: button.opensMenu ? .dashed : .solid,
      seed: seed,
      child: ground,
    );
  }
}
