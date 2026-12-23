import 'package:flutter/widgets.dart';

/// A [label] and its [value] at the two ends of a line, with a line of dots
/// between: 'Room left ........ 12 MB'.
///
/// It is as wide as the room it is given. Where the line is too short for both,
/// the value stands under the label, at the right end and without dots. Both go
/// on in more lines and are never cut.
///
/// One with an [onTap] is at least 48 pixels high where the parent leaves the
/// room. In a higher place the line stands in the middle, and all of the place
/// can be pressed.
///
/// A screen reader hears one item, '1, Mira Velde, 78 plays', which is a button
/// where there is an [onTap]. The dots are painted and no text.
class ValueLine extends StatelessWidget {
  const ValueLine({
    super.key,
    this.number,
    required this.label,
    required this.value,
    this.onTap,
  }) : assert(label != '', 'A value needs a label.');

  /// Its place in a list, typed before the [label]; null for none.
  final int? number;

  final String label;

  /// As a person reads it. The caller leaves out a line whose value is not
  /// known.
  final String value;

  /// Null for a line that cannot be pressed.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
