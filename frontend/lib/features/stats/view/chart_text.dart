import 'dart:math' as math;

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

  TextSpan _spanIn(BuildContext context) => TextSpan(
    text: text,
    style: context.osml
        .type(.detail)
        .copyWith(
          color: context.osml.color(isStrong ? .text : .textMuted),
          fontWeight: isStrong ? const FontWeight(560) : null,
        ),
  );

  /// How wide the widest of [texts] is; 0 without any.
  static double widestAt(BuildContext context, Iterable<String> texts) =>
      texts.fold(
        0,
        (widest, text) => math.max(
          widest,
          typedWidth(context, ChartText(text)._spanIn(context)),
        ),
      );

  @override
  Widget build(BuildContext context) => Text.rich(
    _spanIn(context),
    softWrap: false,
    overflow: TextOverflow.visible,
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
    label: bar.spokenLabel,
    value: bar.number,
    excludeSemantics: true,
    child: child,
  );
}
