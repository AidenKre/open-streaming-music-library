import 'package:flutter/widgets.dart';

import 'pressable.dart';
import 'sign.dart';

enum TickBoxLook {
  ticked(OsmlSign.ticked),
  empty(OsmlSign.unticked),

  /// For what cannot be picked. It takes no press and no focus.
  unpickable(OsmlSign.unpickable);

  const TickBoxLook(this._sign);

  final OsmlSign _sign;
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
        ink: switch (look) {
          .ticked => .firstInk,
          .empty => .textMuted,
          .unpickable => .borderStrong,
        },
      ),
    ),
  );
}
