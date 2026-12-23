import 'package:flutter/widgets.dart';

import 'lettering.dart';
import 'osml_theme.dart';
import 'text_scale_cap.dart';

/// The app's name as plain lettering in one line, in the size of a section's
/// heading and at the horizontal scale of its typeface.
class AppMark extends StatelessWidget {
  const AppMark({super.key, required this.lettering, required this.label});

  /// What is drawn, as it is written.
  final String lettering;

  /// What a screen reader says in place of [lettering].
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    excludeSemantics: true,
    child: OsmlTextScaleCap(
      child: Lettering(
        lettering,
        step: .heading,
        ink: context.osml.color(.text),
        maxLines: 1,
      ),
    ),
  );
}
