import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/low_menu_button.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The buttons for the period before, the shown one, the next and the current
/// one. The shown one opens the picker, and has the long name on a wide page.
///
/// For all time the day of the first listen stands in their place, with nothing
/// there while it is not known.
class StatsPeriodButtons extends StatelessWidget {
  const StatsPeriodButtons(
    this.state,
    this.commands, {
    super.key,
    required this.measures,
  });

  final StatsState state;
  final StatsCommands commands;
  final StatsMeasures measures;

  static const _signWidth = 44.0;

  /// The room before the last button on compact, besides that between two.
  static const _beforeJump = 2.0;

  /// The room that all of it needs in one line at [context], which is below an
  /// [OsmlTextScaleCap]. It has the widest button back to the current period
  /// and holds for all time too, so that another frame keeps the same line.
  double widthAt(BuildContext context, OsmlLayout layout) {
    final periodWidth = switch (state.period) {
      final period? => _periodWidthAt(context, _chooserOf(period), layout),
      null => _leastPeriodWidthAt(context),
    };
    final widestJump = [
      for (final frame in StatsFrame.values)
        if (frame.currentLabel case final label?)
          _jumpWidthAt(context, _jumpNamed(label), layout),
    ].reduce(math.max);
    return 2 * _signWidth + 3 * measures.periodGap + periodWidth + widestJump;
  }

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) => switch (state.period) {
        final period? => _buttons(context, period, layout),
        null => _since(context, layout),
      },
    ),
  );

  Widget _buttons(BuildContext context, StatsPeriod period, OsmlLayout layout) {
    final isWide = layout.atLeast(.wide);
    final chooser = _chooserOf(period);
    final jump = _jumpNamed(
      state.frame.currentLabel!,
      enabled: period.canGoToCurrent,
    );
    return Wrap(
      alignment: isWide ? .end : .start,
      spacing: measures.periodGap,
      runSpacing: measures.periodGap,
      children: [
        SizedBox(
          width: _signWidth,
          child: Button.signOnly(
            sign: .back,
            label: 'Previous $_frameWord',
            kind: .quiet,
            onTap: commands.pressPrevious,
          ),
        ),
        SizedBox(
          width: _periodWidthAt(context, chooser, layout),
          child: isWide ? LowMenuButton(chooser) : chooser,
        ),
        SizedBox(
          width: _signWidth,
          child: Button.signOnly(
            sign: .forward,
            label: 'Next $_frameWord',
            enabled: period.canGoNext,
            onTap: commands.pressNext,
          ),
        ),
        Padding(
          padding: EdgeInsets.only(left: isWide ? 0 : _beforeJump),
          child: SizedBox(
            width: _jumpWidthAt(context, jump, layout),
            child: jump,
          ),
        ),
      ],
    );
  }

  Widget _since(BuildContext context, OsmlLayout layout) => Container(
    constraints: const BoxConstraints(minHeight: 48),
    padding: EdgeInsets.symmetric(horizontal: measures.totalsInset),
    alignment: layout.atLeast(.wide) ? .centerRight : .centerLeft,
    child: Text(
      state.numbers?.since ?? '',
      style: context.osml
          .type(.body)
          .copyWith(color: context.osml.color(.textMuted)),
    ),
  );

  String get _frameWord => state.frame.label.toLowerCase();

  Button _chooserOf(StatsPeriod period) => Button(
    label: measures == .compact ? period.shortTitle : period.title,
    spokenLabel: 'Choose a $_frameWord: ${period.title}',
    opensMenu: true,
    onTap: commands.pressPeriod,
  );

  double _periodWidthAt(
    BuildContext context,
    Button chooser,
    OsmlLayout layout,
  ) => math.max(_leastPeriodWidthAt(context), chooser.widthAt(context, layout));

  double _leastPeriodWidthAt(BuildContext context) =>
      measures.periodWidth * textScaleOf(context);

  Button _jumpNamed(String label, {bool enabled = true}) => Button(
    label: label,
    enabled: enabled,
    onTap: commands.pressCurrentPeriod,
  );

  double _jumpWidthAt(BuildContext context, Button jump, OsmlLayout layout) =>
      jump.widthAt(context, layout) + measures.jumpSides;
}
