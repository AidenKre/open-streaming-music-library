import 'package:flutter/widgets.dart';

import 'box.dart';
import 'button_face.dart';
import 'layout.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'pressed_slab.dart';
import 'sign.dart';
import 'slab.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';
import 'touch_target.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// What the label of a [Button] stands on.
enum _Ground { slab, frame, none }

/// What a [Button] is for, which is how it looks.
enum ButtonKind {
  /// The main action of several, on a [Slab].
  primary(_Ground.slab),

  /// Any other action, in a typed frame.
  outlined(_Ground.frame),

  /// As [outlined], with the label in the first ink: the way back on a wide
  /// layout.
  firstInk(_Ground.frame),

  /// What only leads away, such as the way out of a mode, and on compact the
  /// way back: a faint frame and a muted label.
  quiet(_Ground.frame),

  /// What cannot be undone: frame and label in [OsmlColor.error].
  destructive(_Ground.frame),

  /// Without a frame, in the first ink, for the end of a line: 'Change  >'.
  textOnly(_Ground.none);

  const ButtonKind(this._ground);

  /// Its ground while the button is enabled.
  final _Ground _ground;
}

enum ButtonSize {
  regular(
    lettering: ButtonLettering.regular,
    letteringOnWide: ButtonLettering.regular,
    inset: 0,
  ),

  /// Smaller letters, a little larger on a wide layout. A sign beside a label
  /// in [OsmlColor.text] is in the first ink. A [ButtonKind.textOnly] button,
  /// and one that opens a menu, stay as they are.
  small(
    lettering: ButtonLettering.small,
    letteringOnWide: ButtonLettering.smallOnWide,
    inset: 0,
  ),

  /// As [regular], with the frame or slab 4 pixels inside the target at the top
  /// and at the bottom, for rows that are close together.
  low(
    lettering: ButtonLettering.regular,
    letteringOnWide: ButtonLettering.regular,
    inset: 4,
  );

  const ButtonSize({
    required ButtonLettering lettering,
    required ButtonLettering letteringOnWide,
    required double inset,
  }) : _lettering = lettering,
       _letteringOnWide = letteringOnWide,
       _inset = inset;

  final ButtonLettering _lettering;
  final ButtonLettering _letteringOnWide;

  /// How far the frame or slab stands inside the target at the top and at the
  /// bottom.
  final double _inset;
}

/// Does one thing when it is pressed: 'PLAY', '[ ] SELECT', 'Change  >'.
///
/// A framed one is 44 pixels high and has 15 pixels beside its label, a small
/// one 12; one that is given a size fills it, with the label in the middle.
/// Where there is less room, the sides shrink to 6 pixels, and then the label
/// goes on in more lines and the button grows. A [ButtonKind.textOnly] button
/// is as wide as its text. One made with [Button.signOnly] shows a sign in the
/// place of the label, with 10 pixels beside it, and is at least 44 wide.
///
/// While it is pressed, [OsmlColor.tap] shows through its ground, and a primary
/// one sinks towards its second print. A disabled one has a label in
/// [OsmlColor.textMuted] and a faint frame, also a primary one; the label of a
/// [ButtonKind.quiet] one, which has that ink at rest, is in
/// [OsmlColor.textDisabled]. A busy one keeps the look of its kind.
///
/// A screen reader finds a button named [spokenLabel], or else [label], and a
/// disabled one while it is busy.
class Button extends StatelessWidget {
  const Button({
    super.key,
    required this.label,
    this.spokenLabel,
    this.kind = ButtonKind.outlined,
    this.size = ButtonSize.regular,
    this.sign,
    this.opensMenu = false,
    this.enabled = true,
    this.isBusy = false,
    this.autofocus = false,
    required this.onTap,
  }) : _showsLabel = true,
       assert(label != '', 'A button needs a label.'),
       assert(spokenLabel != '', 'A button needs a spoken label.');

  /// A button for what is known by its sign, such as [OsmlSign.more]. The sign
  /// stands in the place of the label, in its ink.
  const Button.signOnly({
    super.key,
    required OsmlSign this.sign,
    required this.label,
    this.kind = ButtonKind.outlined,
    this.size = ButtonSize.regular,
    this.enabled = true,
    this.isBusy = false,
    required this.onTap,
  }) : spokenLabel = null,
       opensMenu = false,
       autofocus = false,
       _showsLabel = false,
       assert(label != '', 'A button needs a spoken label.');

  /// The least height of a framed one, and the least width and height of one
  /// that shows only its sign. What stands in a line with buttons is as high.
  static const leastSize = Size.square(44);

  /// What it reads, 'Play next', and what is spoken unless [spokenLabel] is
  /// given. It is drawn in capitals, but as it is written on a
  /// [ButtonKind.textOnly] button and on one that opens a menu. A
  /// [Button.signOnly] does not draw it, and it is only spoken.
  final String label;

  /// What is spoken in the place of [label], where another button on the page
  /// has the same one: 'Shuffle library' for one that reads SHUFFLE.
  final String? spokenLabel;
  final ButtonKind kind;
  final ButtonSize size;

  /// Drawn before the label. The signs that lead to another page or close one,
  /// [OsmlSign.back], [OsmlSign.closeDown], [OsmlSign.forward] and
  /// [OsmlSign.closeRight], are set like its letters and two letters away from
  /// it, the last two after it. In a [Button.signOnly] it stands alone in the
  /// place of the label.
  final OsmlSign? sign;

  /// Whether it is drawn as a button that opens a menu: the label is set as
  /// body text, 12 pixels from the left, and [OsmlSign.down] stands at the
  /// right end, in the first ink where the label is in [OsmlColor.text]. A
  /// [Button.signOnly] never is, also where its press opens one.
  final bool opensMenu;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Whether what it started still goes on. Until then it takes no press and no
  /// focus, and [OsmlSign.pending] stands in the place and the ink of [sign].
  /// Where there is none, it stands before the label: on the side of a framed
  /// button, smaller where that is narrow, and past the edge of a
  /// [ButtonKind.textOnly] one. The button stays as large as it was.
  final bool isBusy;

  /// As [Pressable.autofocus]: for the safe answer to a question, so that Enter
  /// gives it.
  final bool autofocus;

  final VoidCallback onTap;

  final bool _showsLabel;

  /// How wide it is at [context], which is below an [OsmlTextScaleCap], on a
  /// page with [layout], where its label has room for one line.
  double widthAt(BuildContext context, OsmlLayout layout) =>
      TouchTarget.widthFor(_faceIn(_letteringOn(layout)).widthAt(context));

  ButtonLettering _letteringOn(OsmlLayout layout) => layout.responsive(
    compact: _letterings.onCompact,
    wide: _letterings.onWide,
  );

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Pressable(
      enabled: enabled && !isBusy,
      autofocus: autofocus,
      onTap: onTap,
      ringOutside: _ground == .none ? 4 : 0,
      builder: (_, states) => Semantics(
        button: true,
        label: spokenLabel ?? label,
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: _showsLabel ? 0 : leastSize.width,
            minHeight: leastSize.height,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              vertical: _ground == .none ? 0 : size._inset,
            ),
            child: _onGround(
              isPressed: states.contains(WidgetState.pressed),
              _face,
            ),
          ),
        ),
      ),
    ),
  );

  _Ground get _ground =>
      kind._ground == .slab && !enabled ? .frame : kind._ground;

  bool get _isOnSlab => _ground == .slab;

  /// What the label and the frame are in; without a frame that is null.
  ({OsmlColor label, OsmlColor? frame}) get _inks => switch (kind) {
    .textOnly => (label: enabled ? .firstInk : .textMuted, frame: null),
    .quiet => (label: enabled ? .textMuted : .textDisabled, frame: .border),
    _ when !enabled => (label: .textMuted, frame: .border),
    .primary => (label: .textInverse, frame: null),
    .outlined => (label: .text, frame: .borderStrong),
    .firstInk => (label: .firstInk, frame: .borderStrong),
    .destructive => (label: .error, frame: .error),
  };

  ({ButtonLettering onCompact, ButtonLettering onWide}) get _letterings {
    if (_ground == .none) return (onCompact: .bare, onWide: .bare);
    if (opensMenu) return (onCompact: .menu, onWide: .menu);
    return (onCompact: size._lettering, onWide: size._letteringOnWide);
  }

  Widget get _face {
    final (:onCompact, :onWide) = _letterings;
    if (onCompact == onWide) return _faceIn(onCompact);
    return OsmlLayoutBuilder(
      builder: (_, layout) => _faceIn(_letteringOn(layout)),
    );
  }

  ButtonFace _faceIn(ButtonLettering lettering) => ButtonFace(
    label: label,
    showsLabel: _showsLabel,
    sign: sign,
    opensMenu: opensMenu,
    isBusy: isBusy,
    isHeavy: _isOnSlab,
    ink: _inks.label,
    lettering: lettering,
  );

  /// What the label stands on.
  Widget _onGround(Widget face, {required bool isPressed}) {
    final seed = label.length;
    return switch (_ground) {
      .slab => PressedSlab(isPressed: isPressed, seed: seed, child: face),
      .frame => Box(
        color: _inks.frame!,
        marks: opensMenu ? .broken : .plain,
        seed: seed,
        child: PressedGround(isPressed: isPressed, child: face),
      ),
      .none => PressedGround(isPressed: isPressed, child: face),
    };
  }
}
