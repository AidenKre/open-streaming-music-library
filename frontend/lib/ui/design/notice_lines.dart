import 'package:flutter/widgets.dart';

import 'osml_theme.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The [title] of a notice and the [detail] under it, in the middle of a room
/// at least 58 pixels high and as wide as its parent makes it.
///
/// A screen reader hears both as one item.
class NoticeLines extends StatelessWidget {
  const NoticeLines({
    super.key,
    required this.title,
    required this.titleStyle,
    required this.detail,
    this.spokenFirst,
    this.isAnnounced = false,
    required this.left,
    required this.right,
    this.below,
  });

  final String title;

  /// The size and the weight of [title] over those of body text.
  final TextStyle titleStyle;

  /// Null when there is none.
  final String? detail;

  /// What a screen reader says before [title]; null for nothing.
  final String? spokenFirst;

  /// Whether a screen reader says the texts by itself when they appear.
  final bool isAnnounced;

  /// The room beside the texts.
  final double left;
  final double right;

  /// Stands under the texts and makes the room higher; null for nothing.
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final detail = this.detail;
    final texts = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 3,
      children: [
        Text(
          title,
          style: osml
              .type(.body)
              .copyWith(color: osml.color(.text))
              .merge(titleStyle),
        ),
        if (detail != null)
          Text(
            detail,
            style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
          ),
      ],
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 58),
      child: Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: Padding(
          padding: EdgeInsets.only(
            left: left,
            right: right,
            top: osml.space(.sm),
            // Two lines stand a little above the middle.
            bottom: osml.space(detail == null || below != null ? .sm : .md),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                container: true,
                liveRegion: isAnnounced,
                label: [?spokenFirst, title, ?detail].join('\n'),
                excludeSemantics: true,
                child: texts,
              ),
              ?below,
            ],
          ),
        ),
      ),
    );
  }
}
