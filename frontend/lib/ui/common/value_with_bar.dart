import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';

/// How large something is: a title with the [value] at the right end, a typed
/// bar of its [share] below, and a [note] under both. What is null is left out.
///
/// It is as wide as the room it is given. Where the title and the value do not
/// fit on one line, the value stands under the title.
class ValueWithBar extends StatelessWidget {
  const ValueWithBar({
    super.key,
    required this.name,
    required this.title,
    this.value,
    this.share,
    this.note,
  });

  /// What a screen reader calls the bar.
  final String name;

  final Widget title;
  final String? value;

  /// From 0 to 1.
  final double? share;

  final Widget? note;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final share = this.share;
    return Padding(
      padding: EdgeInsets.only(top: share == null ? 2 : 4),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          MergeSemantics(
            child: Wrap(
              alignment: .spaceBetween,
              crossAxisAlignment: .end,
              spacing: 12,
              children: [
                title,
                if (value case final value?)
                  Text(
                    value,
                    style: osml.type(.body).copyWith(color: osml.color(.text)),
                  ),
              ],
            ),
          ),
          if (share != null) ...[
            const SizedBox(height: 5),
            ProgressBar(label: name, value: share, look: .typed),
            const SizedBox(height: 4),
          ],
          ?note,
        ],
      ),
    );
  }
}
