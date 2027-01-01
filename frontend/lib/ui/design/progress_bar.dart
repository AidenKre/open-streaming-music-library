import 'package:flutter/widgets.dart';

import 'line_look.dart';
import 'percent_text.dart';
import 'printed_line.dart';

/// How far work that is under way has come: the [part] that is done, from 0 to
/// 1, or null while it is not known. What lies outside is shown and spoken as
/// the nearer end.
typedef WorkProgress = ({double? part});

/// A line that shows how far something is: signs in the first ink up to
/// [value] and thin dashes from there to the end.
///
/// Unknown progress is a third look, neither empty nor full: slanted strokes
/// in the first ink along the whole line.
///
/// It is as wide as the room it is given, 12 pixels high or 24 with
/// [LineLook.typed], and the same at every text size. The line runs through
/// the middle; marks at an end of it reach a few pixels past the box.
///
/// A screen reader hears [label] and [spokenValue] or else a whole percent, or
/// [label] alone while the progress is unknown.
class ProgressBar extends StatelessWidget {
  const ProgressBar({
    super.key,
    required this.label,
    required this.value,
    this.spokenValue,
    this.look = LineLook.thin,
    this.handleInk,
  });

  /// What is under way: 'Downloading Orchard Rain'. It is spoken and not drawn.
  final String label;

  /// The part that is done, from 0 to 1; null while it is unknown. What lies
  /// outside is shown as the nearer end, which its percent names too.
  final double? value;

  /// Spoken as it is for a known [value], in place of the percent:
  /// '1:48 of 4:12'.
  final String? spokenValue;

  final LineLook look;

  /// The colour of the handle at [value]; null for a line without one.
  final Color? handleInk;

  @override
  Widget build(BuildContext context) {
    final value = this.value?.clamp(0.0, 1.0);

    return Semantics(
      container: true,
      label: label,
      value: value == null ? null : spokenValue ?? percentText(value),
      child: PrintedLine(value: value, look: look, handleInk: handleInk),
    );
  }
}
