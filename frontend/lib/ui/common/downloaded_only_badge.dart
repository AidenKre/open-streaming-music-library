import 'package:flutter/widgets.dart';

import 'package:frontend/ui/design/cut_paper.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

const _words = 'Showing downloaded only';

/// Says 'Showing downloaded only', over a list that is narrowed because the app
/// is offline and has no chip that shows it. The page decides when.
///
/// It has no frame, so that it does not look like a button. Its paper is as
/// wide as its words need and begins at the left of a wider place; in less room
/// the words go on in more lines.
///
/// A screen reader hears the words once, as one item, and nothing to press.
class DownloadedOnlyBadge extends StatelessWidget {
  const DownloadedOnlyBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return OsmlTextScaleCap(
      child: Align(
        alignment: Alignment.topLeft,
        widthFactor: 1,
        heightFactor: 1,
        child: Semantics(
          container: true,
          label: _words,
          excludeSemantics: true,
          child: CustomPaint(
            painter: CutPaperPainter(
              color: osml.color(.panelAlt),
              cut: (seed: _words.length, amplitude: 1.4),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: osml.space(.md),
                vertical: osml.space(.sm),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                // Keeps the sign on the first line of words that take several.
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                spacing: osml.space(.sm),
                children: [
                  const Sign(
                    .download,
                    label: _words,
                    size: .small,
                    ink: .firstInk,
                  ),
                  Flexible(
                    child: Text(
                      _words,
                      style: osml
                          .type(.detail)
                          .copyWith(color: osml.color(.text)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
