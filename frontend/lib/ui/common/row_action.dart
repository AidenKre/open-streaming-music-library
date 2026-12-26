import 'dart:ui' show Rect, VoidCallback;

import 'package:flutter/foundation.dart';
import 'package:frontend/ui/design/sign.dart';

/// Something that can be done with a row, offered while a pointer is over it or
/// the keyboard focus is in it, or with all that is selected: 'Play next',
/// '+ Queue'.
@immutable
class RowAction {
  const RowAction({
    required this.label,
    this.sign,
    this.enabled = true,
    required this.onTap,
  }) : assert(label != '', 'An action needs a label.');

  /// As it is spoken. It is drawn in capitals.
  final String label;

  /// Drawn before [label].
  final OsmlSign? sign;

  /// Whether it can be pressed. One that cannot is still shown.
  final bool enabled;

  final VoidCallback onTap;
}

/// Asks for the menu of the item [id]. [anchor] is what the menu opens beside,
/// on the screen: the '...' that was pressed, or the point that was pressed on
/// the row, without a size. It is the whole row for a key and a screen reader.
typedef RowMenuCallback = void Function(String id, Rect anchor);
