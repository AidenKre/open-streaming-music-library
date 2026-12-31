import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/features/stats/view/stats_period_buttons.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/tab_strip.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// What stands above the numbers: the line of the sync, the note, the frames
/// and the buttons of the period.
///
/// On compact the buttons stand below the frames. On a wide page they stand at
/// the right end of the same line, or above the frames where that line is too
/// short for both.
class StatsControls extends StatelessWidget {
  const StatsControls(
    this.state,
    this.commands, {
    super.key,
    required this.measures,
    required this.buttonsKey,
    this.hasLineInHeader = false,
  });

  final PeriodState state;
  final PeriodCommands commands;
  final StatsMeasures measures;

  /// Of the buttons of the period, wherever they stand.
  final Key buttonsKey;

  /// Whether the header of a wide page has a line below its title, which takes
  /// part of the room above the frames.
  final bool hasLineInHeader;

  /// The room above the frames of a wide page below such a line.
  static const _aboveFramesBelowLine = 17.0;

  /// The room below the buttons where they stand above the frames.
  static const _belowRaisedButtons = 12.0;

  /// How far the buttons are raised there, so that their frames begin where
  /// their place does.
  static const _raisedBy = 2.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (context, layout) =>
          layout.atLeast(.wide) ? _wide(layout) : _compact(context),
    ),
  );

  Widget _compact(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Padding(padding: _margins, child: _lines),
      SizedBox(height: measures.aboveFrames),
      _framesWith(margin: measures.left),
      SizedBox(height: context.osml.space(.xs)),
      Padding(
        padding: _margins,
        child: StatsPeriodButtons(
          state,
          commands,
          key: buttonsKey,
          measures: measures,
        ),
      ),
    ],
  );

  Widget _wide(OsmlLayout layout) => Padding(
    padding: _margins,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final frames = _framesWith(margin: 0);
        final framesWidth = frames.widthAt(context, layout);
        final buttons = StatsPeriodButtons(
          state,
          commands,
          key: buttonsKey,
          measures: measures,
        );
        final isOneLine =
            framesWidth +
                context.osml.space(.lg) +
                buttons.widthAt(context, layout) <=
            constraints.maxWidth;
        return Column(
          crossAxisAlignment: .stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: hasLineInHeader
                    ? _aboveFramesBelowLine
                    : measures.aboveFrames,
              ),
              child: Column(
                mainAxisAlignment: .end,
                crossAxisAlignment: .stretch,
                children: [
                  _lines,
                  if (!isOneLine) ...[
                    PulledUp(by: _raisedBy, child: buttons),
                    const SizedBox(height: _belowRaisedButtons),
                  ],
                ],
              ),
            ),
            Row(
              mainAxisAlignment: .spaceBetween,
              children: [
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: framesWidth),
                    child: frames,
                  ),
                ),
                if (isOneLine) buttons,
              ],
            ),
          ],
        );
      },
    ),
  );

  EdgeInsets get _margins =>
      EdgeInsets.only(left: measures.left, right: measures.right);

  Widget get _lines => Column(
    crossAxisAlignment: .stretch,
    children: [
      SyncLineView(
        line: state.syncLine,
        onTryAgain: commands.pressRefresh,
        onOpenSettings: commands.pressSettings,
      ),
      if (state.note case final note?) StatusLine.running(note),
    ],
  );

  TabStrip<StatsFrame> _framesWith({required double margin}) => TabStrip(
    tabs: [
      for (final frame in StatsFrame.values)
        StripTab(frame, label: frame.label),
    ],
    chosen: state.frame,
    look: .framed,
    margin: margin,
    onChosen: commands.setFrame,
  );
}
