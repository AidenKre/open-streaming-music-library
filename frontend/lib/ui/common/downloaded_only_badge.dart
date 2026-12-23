import 'package:flutter/widgets.dart';

import '../design/cut_paper.dart';
import '../design/osml_theme.dart';
import '../design/sign.dart';
import '../design/text_scale_cap.dart';

const _words = 'Showing downloaded only';

/// Says 'Showing downloaded only', over a list that is narrowed because the app
/// is offline and has no chip that shows it. The page decides when.
///
/// The sign of a download in the first ink and the words in detail text, on a
/// scrap of cut paper without a frame, so that it does not look like a button.
/// It is as wide as its words need; in less room they go on in more lines.
///
/// A screen reader hears the words once, as one item, and nothing to press.
class DownloadedOnlyBadge extends StatelessWidget {
  const DownloadedOnlyBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return OsmlTextScaleCap(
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
    );
  }
}
