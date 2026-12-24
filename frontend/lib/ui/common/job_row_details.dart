import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import 'job_row.dart';
import 'job_row_words.dart';
import 'row_words.dart';

/// The details of [row] in small letters, in as many lines as they need. Where
/// it [hasSign], that of its status stands before the first line.
class JobRowDetails extends StatelessWidget {
  const JobRowDetails(this.row, {super.key, required this.hasSign});

  final JobRow row;
  final bool hasSign;

  /// The room for the sign in the first line, in widths of a letter.
  static const _signRoom = 14 / 8;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => Stack(
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, part) in _parts(context, room.maxWidth).indexed)
              Text.rich(_spanOf(context, part, isFirst: index == 0)),
          ],
        ),
        if (row.status case final status? when hasSign)
          _signOf(context, status),
      ],
    ),
  );

  Widget _signOf(BuildContext context, JobStatus status) {
    final scale = textScaleOf(context);
    return Positioned(
      left: 0,
      top: 0,
      width: 8 * scale,
      height: 16 * scale,
      child: Center(
        child: Sign(
          status.sign,
          label: status.word,
          size: .small,
          ink: status.ink,
        ),
      ),
    );
  }

  /// The details in parts that each begin a line. One joins the part before it
  /// where all of it fits on the last line of that.
  List<String> _parts(BuildContext context, double width) {
    final ruler = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    int linesOf(String part, {required bool isFirst}) {
      ruler
        ..text = _spanOf(context, part, isFirst: isFirst)
        ..layout(maxWidth: width);
      return ruler.computeLineMetrics().length;
    }

    final parts = <String>[];
    for (final detail in row.details) {
      if (parts.isNotEmpty) {
        final isFirst = parts.length == 1;
        final joined = '${parts.last}${RowWords.betweenFacts}$detail';
        if (linesOf(joined, isFirst: isFirst) ==
            linesOf(parts.last, isFirst: isFirst)) {
          parts.last = joined;
          continue;
        }
      }
      parts.add(detail);
    }
    ruler.dispose();
    // The sign needs its line also where there is nothing to say.
    return parts.isEmpty && hasSign ? [''] : parts;
  }

  TextSpan _spanOf(BuildContext context, String part, {required bool isFirst}) {
    final osml = context.osml;
    final style = osml
        .type(.detail)
        .copyWith(color: osml.color(row.status?.detailsInk ?? .textMuted));
    return TextSpan(
      style: style,
      children: [
        if (isFirst && hasSign)
          // A space that is as wide as that, in a line that is no higher.
          TextSpan(
            text: '\u00A0',
            style: TextStyle(
              fontSize: style.fontSize! * _signRoom,
              height: style.height! / _signRoom,
            ),
          ),
        TextSpan(text: part),
      ],
    );
  }
}
