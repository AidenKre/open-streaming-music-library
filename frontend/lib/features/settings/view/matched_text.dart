import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// [text] in [style]. Where it has the letters that were [searched] for, the
/// first of them stand on a ground in the first ink, and the text is bolder.
class MatchedText extends StatelessWidget {
  const MatchedText(
    this.text, {
    super.key,
    required this.searched,
    required this.style,
  });

  final String text;

  /// Empty: nothing is.
  final String searched;
  final TextStyle style;

  static const _groundOpacity = 0.5;

  @override
  Widget build(BuildContext context) {
    final match = searched.isEmpty
        ? null
        : RegExp(
            RegExp.escape(searched),
            caseSensitive: false,
            unicode: true,
          ).firstMatch(text);
    if (match == null) return Text(text, style: style);

    final osml = context.osml;
    final bold = style.copyWith(fontWeight: FontWeight.w600);
    return Text.rich(
      TextSpan(
        style: bold,
        children: [
          TextSpan(text: text.substring(0, match.start)),
          TextSpan(
            text: match[0],
            style: bold.copyWith(
              color: osml.color(.text),
              backgroundColor: osml
                  .color(.firstInk)
                  .withValues(alpha: _groundOpacity),
            ),
          ),
          TextSpan(text: text.substring(match.end)),
        ],
      ),
    );
  }
}
