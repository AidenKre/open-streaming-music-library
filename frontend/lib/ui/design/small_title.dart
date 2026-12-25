import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

/// The name of what a page is about in letters as small as its text: in the
/// slim head, and on a page that has it so from its top on.
class SmallTitle extends StatelessWidget {
  const SmallTitle(this.text, {super.key, this.maxLines});

  final String text;

  /// A longer one is cut at the end of these lines; null for no limit.
  final int? maxLines;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: maxLines,
    overflow: maxLines == null ? null : TextOverflow.ellipsis,
    style: context.osml
        .type(.body)
        .copyWith(
          color: context.osml.color(.text),
          fontWeight: OsmlWeight.strong,
        ),
  );
}
