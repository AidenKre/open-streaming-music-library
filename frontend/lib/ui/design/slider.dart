import 'package:flutter/widgets.dart';

import 'line_look.dart';

/// Sets a value on a line by hand: a [LineLook] line with a tilted handle at
/// [value]. The line looks as that of a progress bar, also while the value is
/// unknown; then there is no handle.
///
/// It shows what [value] says and only reports. The one exception is a drag:
/// until it ends the handle is under the finger, whatever [value] becomes.
/// A finger that scrolls the page moves nothing.
///
/// The line is as wide as the room it is given and the target 48 pixels high,
/// with the line in its middle. At the ends the handle reaches a few pixels
/// past the box. The handle is in the text colour, while it is dragged in that
/// of a press. A disabled slider is printed in the muted text colour. The
/// focus shows as the ring of a pressable.
///
/// With the focus on it, the right and up arrow keys add a [step] and the left
/// and down ones take one off, on and on while the key is held. The focus stays
/// on it at both ends and while the value is unknown.
///
/// A screen reader finds a slider named [label], hears the value it shows in
/// the words of [valueInWords], and moves it by a [step].
class Slider extends StatefulWidget {
  const Slider({
    super.key,
    required this.label,
    required this.value,
    required this.valueInWords,
    required this.step,
    this.look = LineLook.thin,
    this.enabled = true,
    required this.onChanging,
    required this.onChanged,
    required this.onCancelled,
  });

  /// What it sets: 'Position'. It is spoken and not drawn.
  final String label;

  /// The part of the line before the handle, from 0 to 1. While it is null, for
  /// unknown, no new input is taken and no value is spoken.
  final double? value;

  /// A value from 0 to 1 as it is spoken: '1:48 of 4:12'.
  final String Function(double value) valueInWords;

  /// How far one key press moves it, as a part of the line.
  final double step;

  final LineLook look;

  /// Whether it can be moved. One that cannot takes no press and no focus; a
  /// drag that is going on ends without a report.
  final bool enabled;

  /// Called with each value on the way while it is dragged.
  final ValueChanged<double> onChanging;

  /// Called once with the new value: when a drag is let go, for a tap on the
  /// line, and for each step. A step at the end of the line reports nothing.
  final ValueChanged<double> onChanged;

  /// Called in place of [onChanged] when the system takes a drag away, with
  /// the value from before the drag, for a caller that followed [onChanging].
  final ValueChanged<double> onCancelled;

  @override
  State<Slider> createState() => _SliderState();
}

class _SliderState extends State<Slider> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
