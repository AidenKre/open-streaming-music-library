import 'package:flutter/widgets.dart';

import 'sign.dart';
import 'tokens.dart';

enum RoundButtonSize {
  /// In a player bar: a ring with a radius of 14 pixels.
  small,

  /// On the compact player: a ring with a radius of 18 pixels.
  regular,

  /// On the wide player, and beside a name: a ring with a radius of 20 pixels.
  large,
}

/// A sign in a thin typed ring, for what is known by its sign: the controls of
/// the player.
///
/// The ring and the sign are printed twice. [OsmlSign.play] and
/// [OsmlSign.pause], the main ones of the controls, have a larger sign and a
/// ring in [OsmlColor.text]. The ring grows with the text, as the sign does.
///
/// Pressed, disabled and busy it looks and is spoken as a framed `Button`, and
/// [OsmlSign.pending] stands in the place of the sign while it is busy.
class RoundButton extends StatelessWidget {
  const RoundButton({
    super.key,
    required this.sign,
    required this.label,
    this.size = RoundButtonSize.regular,
    this.isOn,
    this.enabled = true,
    this.isBusy = false,
    required this.onTap,
  }) : assert(label != '', 'A round button needs a spoken label.');

  final OsmlSign sign;

  /// What a screen reader says: 'Next track'. It is not drawn.
  final String label;
  final RoundButtonSize size;

  /// Whether what it turns on is on, such as shuffle: then its sign and its
  /// ring are in the first ink. A screen reader says which. Null for a button
  /// that turns nothing on.
  final bool? isOn;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Whether what it started still goes on. Until then it takes no press and no
  /// focus.
  final bool isBusy;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
