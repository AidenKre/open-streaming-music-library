import 'package:flutter/widgets.dart';

import 'cut_paper.dart';
import 'osml_theme.dart';
import 'reason_line.dart';
import 'text_scale_cap.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The content of a frame or slab: [words] with [mark] before their first line
/// and [reason] below them. It is at least 38 pixels high.
class MenuLine extends StatelessWidget {
  const MenuLine({super.key, this.mark, required this.words, this.reason});

  final Widget? mark;
  final Widget words;
  final String? reason;

  @override
  Widget build(BuildContext context) {
    final body = context.osml.type(.body);
    final scaler = MediaQuery.textScalerOf(context);

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 38),
      child: Align(
        heightFactor: 1,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 22 + 24 * textScaleOf(context),
                height: scaler.scale(body.fontSize!) * body.height!,
                child: OverflowBox(maxHeight: double.infinity, child: mark),
              ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    words,
                    if (reason case final reason?) ReasonLine(reason),
                  ],
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}

/// The paper of what a mouse is over, has the focus or is marked, under
/// [child].
class HotGround extends StatelessWidget {
  const HotGround({super.key, required this.isHot, required this.child});

  final bool isHot;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: isHot
        ? CutPaperPainter(
            color: context.osml.color(.selection),
            cut: (seed: 31, amplitude: 0.6),
          )
        : null,
    child: child,
  );
}
