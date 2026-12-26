import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// A quiet sentence in the small size, its lines as far apart as drawn. On a
/// phone it wraps after forty letters, before the page ends.
class MutedDetail extends StatelessWidget {
  const MutedDetail(this.text, {super.key, this.wideWidth = double.infinity});

  static const _compactWidth = 324.0;
  static const _linePitch = 19.0;

  final String text;

  /// The most it is wide on a wider layout, at the plain text size.
  final double wideWidth;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final width = layout.responsive(compact: _compactWidth, wide: wideWidth);
      final sentence = _buildSentence(context);
      if (width == double.infinity) return sentence;
      return Align(
        alignment: .topLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width * textScaleOf(context)),
          child: sentence,
        ),
      );
    },
  );

  Widget _buildSentence(BuildContext context) {
    final style = context.osml.type(.detail);
    return OsmlTextScaleCap(
      child: Text(
        text,
        style: style.copyWith(
          color: context.osml.color(.textMuted),
          height: _linePitch / style.fontSize!,
        ),
      ),
    );
  }
}
