import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/menu_press.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// A [label] and its [value] at the two ends of a line, with a line of dots
/// between: 'Room left ........ 12 MB'.
///
/// It is as wide as the room it is given. Where the line is too short for both,
/// the value stands under the label, at the right end and without dots. Both go
/// on in more lines and are never cut.
///
/// One that can be pressed is at least [minHeight] high where the parent leaves
/// the room. In a higher place the line stands in the middle, and all of the
/// place can be pressed.
///
/// A screen reader hears one item, '1, Mira Velde, 78 plays', which is a button
/// where there is an [onTap]. The dots are painted and no text.
class ValueLine extends StatelessWidget {
  const ValueLine({
    super.key,
    this.number,
    this.hasBullet = false,
    required this.label,
    required this.value,
    this.mark,
    this.shortValue,
    this.onTap,
    this.onLongPress,
    this.onRightClick,
    this.minHeight = 48,
  }) : assert(label != '', 'A value needs a label.');

  /// Its place in a list, typed before the [label]; null for none.
  final int? number;

  /// Whether a dot is typed before the [label], as on a line of a list without
  /// an order. It is not spoken.
  final bool hasBullet;

  /// The dot of [hasBullet] and the room after it, also for a line of the same
  /// list that has no value.
  static const bullet = '·  ';

  final String label;

  /// As a person reads it. The caller leaves out a line whose value is not
  /// known.
  final String value;

  /// What is special about the value, such as 'different'. A marked value is
  /// typed bold in another ink, and the word is spoken after it.
  final String? mark;

  /// Stands in the place of [value] on a line too short for both the label and
  /// [value]. A screen reader hears [value] all the same.
  final String? shortValue;

  /// Null for a line that cannot be tapped.
  final VoidCallback? onTap;

  /// Given where the menu belongs. A screen reader has it as 'More actions'.
  final ValueChanged<Rect>? onLongPress;

  /// As [onLongPress], for a right-click and the menu key.
  final ValueChanged<Rect>? onRightClick;

  /// The least height of a line that can be pressed.
  final double minHeight;

  bool get _takesPresses =>
      onTap != null || onLongPress != null || onRightClick != null;

  @override
  Widget build(BuildContext context) {
    return OsmlTextScaleCap(
      child: !_takesPresses
          ? Semantics(
              container: true,
              label: _spokenText,
              excludeSemantics: true,
              child: _line(),
            )
          : _pressable(context),
    );
  }

  Widget _pressable(BuildContext context) {
    final longPress = pressForMenu(context, onLongPress);
    return Pressable(
      onTap: onTap ?? () {},
      onLongPress: longPress,
      onRightClick: pressForMenu(context, onRightClick),
      ringOutside: 4,
      minHeight: minHeight,
      builder: (_, states) => Semantics(
        button: onTap != null,
        label: _spokenText,
        excludeSemantics: true,
        customSemanticsActions: moreActionsOf(longPress),
        child: PressedGround(
          isPressed: onTap != null && states.contains(WidgetState.pressed),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: _line(),
          ),
        ),
      ),
    );
  }

  String get _spokenText => [?number, label, value, ?mark].join(', ');

  Widget _line() => Align(
    alignment: Alignment.centerLeft,
    heightFactor: 1,
    child: LayoutBuilder(
      builder: (context, room) => _typed(context, room.maxWidth),
    ),
  );

  /// The room between the dots and the words at both ends of them.
  static const _besideDots = 8.0;

  /// Less room than this for the dots is too little for a line of them.
  static const _leastDots = 6.0;

  Widget _typed(BuildContext context, double width) {
    final osml = context.osml;
    TextSpan typed(String text, OsmlColor ink, {FontWeight? weight}) =>
        TextSpan(
          text: text,
          style: osml
              .type(.body)
              .copyWith(color: osml.color(ink), fontWeight: weight),
        );
    final start = typed(
      '${hasBullet ? bullet : ''}${[?number, label].join('  ')}',
      .textMuted,
    );
    TextSpan typedValue(String text) => mark == null
        ? typed(text, .text)
        : typed(text, .secondInk, weight: FontWeight.w700);
    final dotsFrom = typedWidth(context, start) + _besideDots;
    double dotsToBefore(TextSpan end) =>
        width - typedWidth(context, end) - _besideDots;
    var end = typedValue(value);
    var dotsTo = dotsToBefore(end);
    if (dotsTo - dotsFrom < _leastDots) {
      if (shortValue case final shortValue?) {
        end = typedValue(shortValue);
        dotsTo = dotsToBefore(end);
      }
    }
    if (dotsTo - dotsFrom < _leastDots) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text.rich(start),
          Text.rich(end, textAlign: TextAlign.end),
        ],
      );
    }
    return CustomPaint(
      painter: _DotsPainter(
        from: dotsFrom,
        to: dotsTo,
        scale: textScaleOf(context),
        ink: osml.color(.border),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [Text.rich(start), Text.rich(end)],
      ),
    );
  }
}

/// Types a line of dots at the foot of the letters.
class _DotsPainter extends CustomPainter {
  const _DotsPainter({
    required this.from,
    required this.to,
    required this.scale,
    required this.ink,
  });

  final double from;
  final double to;
  final double scale;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) =>
      InkMarks(canvas, weight: FontWeight.w600)
        ..strikeLine(
          MarkLine('.', gap: 6 * scale, size: 11 * scale),
          Offset(from, 12 * scale),
          Offset(to, 12 * scale),
          ink: ink,
          seed: 0,
        )
        ..dispose();

  @override
  bool shouldRepaint(_DotsPainter old) =>
      from != old.from || to != old.to || scale != old.scale || ink != old.ink;
}
