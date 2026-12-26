import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rough_cut.dart';
import 'package:frontend/ui/design/tokens.dart';

/// [text]. The first letters in it that were [searched] for lie on a strip in
/// the first ink, and it is bold then.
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

  static const _stripOpacity = 0.5;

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

    return _OnStrip(
      letters: TextSelection(baseOffset: match.start, extentOffset: match.end),
      color: osml.color(.firstInk).withValues(alpha: _stripOpacity),
      child: Text.rich(
        TextSpan(
          style: bold,
          children: [
            TextSpan(text: text.substring(0, match.start)),
            TextSpan(
              text: match[0],
              style: bold.copyWith(color: osml.color(.text)),
            ),
            TextSpan(text: text.substring(match.end)),
          ],
        ),
      ),
    );
  }
}

/// Paints a strip cut by hand behind the [letters] of a [Text], one in each
/// line that they are in.
class _OnStrip extends SingleChildRenderObjectWidget {
  const _OnStrip({
    required this.letters,
    required this.color,
    required Text super.child,
  });

  final TextSelection letters;
  final Color color;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOnStrip(letters, color);

  @override
  void updateRenderObject(BuildContext context, _RenderOnStrip renderObject) =>
      renderObject
        ..letters = letters
        ..color = color;
}

class _RenderOnStrip extends RenderProxyBox {
  _RenderOnStrip(this._letters, this._color);

  TextSelection _letters;
  set letters(TextSelection value) {
    if (value == _letters) return;
    _letters = value;
    markNeedsPaint();
  }

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final paragraph = child! as RenderParagraph;
    for (final box in paragraph.getBoxesForSelection(_letters)) {
      final strip = cutRoughly(
        box.toRect().inflate(1),
        seed: _letters.start + _letters.end,
        amplitude: 0.5,
      );
      context.canvas.drawPath(strip.shift(offset), Paint()..color = _color);
    }
    super.paint(context, offset);
  }
}
