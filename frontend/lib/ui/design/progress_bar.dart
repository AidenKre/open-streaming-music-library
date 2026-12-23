import 'package:flutter/widgets.dart';

import 'line_look.dart';
import 'osml_theme.dart';
import 'printed_line.dart';

/// A line that shows how far something is: signs in the first ink up to
/// [value] and thin dashes from there to the end.
///
/// Unknown progress is a third look, neither empty nor full: slanted strokes
/// in the first ink along the whole line.
///
/// It is as wide as the room it is given, 12 pixels high or 24 with
/// [LineLook.typed], and the same at every text size. The line runs through
/// the middle; the outermost signs stand on its ends and reach a few pixels
/// past the box.
///
/// A screen reader hears [label] and a whole percent, or [label] alone while
/// the progress is unknown.
class ProgressBar extends StatelessWidget {
  const ProgressBar({
    super.key,
    required this.label,
    required this.value,
    this.look = LineLook.thin,
  });

  /// What is under way: 'Downloading Orchard Rain'. It is spoken and not drawn.
  final String label;

  /// The part that is done, from 0 to 1; null while it is unknown. What lies
  /// outside is shown and spoken as the nearer end.
  final double? value;

  final LineLook look;

  @override
  Widget build(BuildContext context) {
    final value = this.value?.clamp(0.0, 1.0);
    final color = context.osml.color;

    return Semantics(
      container: true,
      label: label,
      value: value == null ? null : '${(value * 100).round()}%',
      child: PrintedLine(
        value: value,
        look: look,
        inks: (
          signs: color(.firstInk),
          secondPrint: color(.secondInk),
          dashes: color(.borderStrong),
          handle: null,
        ),
        height: switch (look) {
          .thin => 12,
          .typed => 24,
        },
      ),
    );
  }
}
