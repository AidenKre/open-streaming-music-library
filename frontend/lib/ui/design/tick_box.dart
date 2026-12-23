import 'package:flutter/widgets.dart';

import 'pressable.dart';
import 'sign.dart';
import 'tokens.dart';

enum TickBoxLook {
  ticked(OsmlSign.ticked, weight: SignWeight.heavy, ink: OsmlColor.firstInk),
  empty(
    OsmlSign.unticked,
    weight: SignWeight.regular,
    ink: OsmlColor.textMuted,
  ),

  /// For what cannot be picked. It takes no press and no focus. It is not faded
  /// itself: the row or cover it stands on fades as a whole.
  unpickable(
    OsmlSign.unpickable,
    weight: SignWeight.regular,
    ink: OsmlColor.textMuted,
  );

  const TickBoxLook(
    this._sign, {
    required SignWeight weight,
    required OsmlColor ink,
  }) : _weight = weight,
       _ink = ink;

  final OsmlSign _sign;
  final SignWeight _weight;
  final OsmlColor _ink;
}

/// A tick box with no word beside it, for a row or a cover that is picked.
///
/// A screen reader finds a checkbox named [label], ticked or not, and a
/// disabled one where it cannot be picked.
class TickBox extends StatelessWidget {
  const TickBox({
    super.key,
    required this.look,
    required this.label,
    required this.onTap,
  });

  final TickBoxLook look;

  /// What is picked with it: 'Night Drive'.
  final String label;

  /// Never called while it is [TickBoxLook.unpickable].
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    enabled: look != .unpickable,
    onTap: onTap,
    builder: (_, _) => Semantics(
      checked: look == .ticked,
      child: Sign(
        look._sign,
        label: label,
        weight: look._weight,
        ink: look._ink,
      ),
    ),
  );
}
