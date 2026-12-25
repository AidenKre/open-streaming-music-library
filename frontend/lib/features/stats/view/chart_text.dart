import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// A label or a number of a chart, in one line.
class ChartText extends StatelessWidget {
  const ChartText(this.text, {super.key, this.isStrong = false});

  final String text;

  /// Whether it is in the ink of running text, and a little bolder.
  final bool isStrong;

  static TextStyle _styleIn(BuildContext context) => context.osml
      .type(.detail)
      .copyWith(color: context.osml.color(.textMuted));

  /// How wide the widest of [texts] is; 0 without any.
  static double widestAt(BuildContext context, Iterable<String> texts) {
    var widest = 0.0;
    for (final text in texts) {
      final span = TextSpan(text: text, style: _styleIn(context));
      final width = typedWidth(context, span);
      if (width > widest) widest = width;
    }
    return widest;
  }

  @override
  Widget build(BuildContext context) => Text(
    text,
    softWrap: false,
    overflow: TextOverflow.visible,
    style: isStrong
        ? _styleIn(context).copyWith(
            color: context.osml.color(.text),
            fontWeight: const FontWeight(560),
          )
        : _styleIn(context),
  );
}

/// What a screen reader hears of [bar] in the place of [child]: its time, with
/// its number as the value.
class SpokenBar extends StatelessWidget {
  const SpokenBar(this.bar, {super.key, required this.child});

  final StatsBar bar;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: bar.label,
    value: bar.number,
    excludeSemantics: true,
    child: child,
  );
}
