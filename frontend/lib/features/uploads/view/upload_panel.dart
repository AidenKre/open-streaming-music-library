import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/typed_frame.dart';

/// A framed paper beside or between the rows, headed by [title].
class UploadPanel extends StatelessWidget {
  const UploadPanel({
    super.key,
    required this.title,
    required this.isWide,
    required this.seed,
    this.corner,
    this.titleRoom = 0,
    required this.children,
  });

  final String title;
  final bool isWide;

  /// Picks how the paper is cut.
  final int seed;

  /// Stands at the upper right corner, beside the [title].
  final Widget? corner;

  /// Beyond the usual room above the [title].
  final double titleRoom;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final side = isWide ? 20.0 : 16.0;
    final top = (isWide ? 20.0 : 14.0) + titleRoom;
    const bottom = 10.0;
    return Box(
      filled: true,
      marks: FrameMarks.broken,
      seed: seed,
      child: Stack(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(side, top, side, bottom),
            child: Column(
              mainAxisSize: .min,
              crossAxisAlignment: .stretch,
              children: [
                SpacedCapitals(title, ink: .secondInk),
                ...children,
              ],
            ),
          ),
          if (corner case final corner?)
            Positioned(
              top: isWide ? 8 : 2,
              right: isWide ? 16 : 10,
              child: corner,
            ),
        ],
      ),
    );
  }
}

/// The first line of an [UploadPanel]. Beside a corner button, one that is too
/// long to end before the button begins below it.
class PanelLine extends StatelessWidget {
  const PanelLine(
    this.text, {
    super.key,
    required this.isWide,
    this.isBesideCorner = false,
  });

  final String text;
  final bool isWide;
  final bool isBesideCorner;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final style = osml.type(.body).copyWith(color: osml.color(.text));
    final line = Text(text, style: style);
    if (!isBesideCorner) return line;
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        // The frame of the button stands a little inside its target.
        final fits = painter.width <= constraints.maxWidth - (isWide ? 88 : 72);
        painter.dispose();
        return Padding(
          padding: EdgeInsets.only(
            top: fits ? 0 : osml.space(isWide ? .sm : .md),
          ),
          child: line,
        );
      },
    );
  }
}
