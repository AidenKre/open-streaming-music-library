import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// [text]. The first letters in it that were [searched] for stand on a ground
/// in the first ink, and it is bold then.
class MatchedText extends StatelessWidget {
  const MatchedText(
    this.text, {
    super.key,
    required this.searched,
    required this.step,
    required this.ink,
    this.isBold = false,
  });

  final String text;

  /// Empty: nothing is.
  final String searched;
  final OsmlType step;
  final OsmlColor ink;
  final bool isBold;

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
    final osml = context.osml;
    final plain = osml.type(step).copyWith(color: osml.color(ink));
    final bold = plain.copyWith(fontWeight: FontWeight.w600);
    if (match == null) return Text(text, style: isBold ? bold : plain);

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
