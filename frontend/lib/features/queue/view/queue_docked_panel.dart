import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_heads.dart';
import 'package:frontend/features/queue/view/queue_measures.dart';
import 'package:frontend/features/queue/view/queue_section.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rough_cut.dart';
import 'package:frontend/ui/design/scrolling_content.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The queue beside a page of a wide frame, on a paper that goes on past the
/// right edge of the window. Its head stays while the rows scroll.
class QueueDockedPanel extends StatelessWidget {
  const QueueDockedPanel({super.key});

  /// The room above the head, so that it does not cover the cut edge.
  static const _edgeRoom = 2.0;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _PaperPainter(
      paper: context.osml.color(.panelAlt),
      edgeInk: context.osml.color(.borderStrong),
    ),
    child: SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(top: _edgeRoom),
        child: OsmlTextScaleCap(
          child: OsmlLayoutBuilder(
            builder: (context, layout) {
              final headHeight = 91 * textScaleOf(context);
              return ScrollingContent.slivers(
                slivers: [
                  PinnedHeaderSliver(
                    child: SizedBox(
                      height: headHeight,
                      child: _Head(QueueMeasures.of(context, layout, .docked)),
                    ),
                  ),
                  QueueSection(placement: .docked, topInset: headHeight),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// QUEUE with what is to come below it, and Hide. Rows that scroll go under it.
class _Head extends ConsumerWidget {
  const _Head(this.measures);

  final QueueMeasures measures;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final left = measures.left - measures.rowLeft;
    return Padding(
      // The marks along the edge of the paper stay in sight.
      padding: EdgeInsets.only(left: measures.rowLeft),
      child: ColoredBox(
        color: context.osml.color(.panelAlt),
        child: Stack(
          children: [
            Positioned(
              left: left,
              top: 20,
              child: const Display('Queue', step: .displayCompact),
            ),
            Positioned(
              right: measures.right,
              top: 19,
              child: Button(
                label: 'Hide',
                sign: .closeRight,
                kind: .textOnly,
                onTap: ref.read(queueCommandsProvider(.docked)).toggleDocked,
              ),
            ),
            Positioned(
              left: left,
              right: measures.right,
              bottom: 5,
              child: QueueToCome(ref.watch(queueStateProvider(.docked))),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints the paper, with typed marks along its left edge.
class _PaperPainter extends CustomPainter {
  const _PaperPainter({required this.paper, required this.edgeInk});

  final Color paper;
  final Color edgeInk;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      cutRoughly(
        Rect.fromLTRB(0, 0, size.width + 12, size.height),
        seed: 41,
        amplitude: 1.3,
      ),
      Paint()..color = paper,
    );
    InkMarks.kept(canvas, weight: .w400)
      ..strikeLine(
        const MarkLine(":.:'|:", gap: 9, size: 9.5, missing: 0.2),
        const Offset(3, 8),
        Offset(3, size.height - 8),
        ink: edgeInk,
        seed: 42,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_PaperPainter old) =>
      paper != old.paper || edgeInk != old.edgeInk;
}
