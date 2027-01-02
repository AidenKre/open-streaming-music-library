import 'package:flutter/widgets.dart';

import 'layout.dart';
import 'tab_strip.dart';
import 'text_scale_cap.dart';

/// The [strip] no wider than its tabs, so that something can stand beside it.
class TightTabStrip extends StatelessWidget {
  const TightTabStrip(this.strip, {super.key});

  final TabStrip strip;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: strip.widthAt(context, layout)),
        child: strip,
      ),
    ),
  );
}
