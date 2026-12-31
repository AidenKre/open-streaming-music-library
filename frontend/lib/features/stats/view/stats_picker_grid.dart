import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/chart_text.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:intl/intl.dart';

/// How the pages of the picker of a frame are laid out and spoken.
enum PickerForm {
  days(
    columns: 7,
    rowHeight: 44,
    aboveCells: 12,
    chosenInset: 2,
    pageWord: 'month',
    dateForm: 'd MMMM y',
  ),
  months(
    columns: 4,
    rowHeight: 56,
    aboveCells: 22,
    chosenInset: 4,
    pageWord: 'year',
    dateForm: 'MMMM y',
  ),
  years(
    columns: 3,
    rowHeight: 56,
    aboveCells: 22,
    chosenInset: 4,
    pageWord: 'years',
    dateForm: 'y',
  );

  const PickerForm({
    required this.columns,
    required this.rowHeight,
    required this.aboveCells,
    required this.chosenInset,
    required this.pageWord,
    required this.dateForm,
  });

  factory PickerForm.of(StatsFrame frame) => switch (frame) {
    .day || .week => days,
    .month => months,
    .year => years,
    .allTime => throw StateError('All time has no picker.'),
  };

  final int columns;
  final double rowHeight;

  /// The room between the head of the sheet and what stands below it.
  final double aboveCells;

  /// The room above and below the ground of what is chosen.
  final double chosenInset;

  /// What one page holds: 'Previous month'.
  final String pageWord;

  /// How a cell's date is said.
  final String dateForm;
}

/// The cells of a page of the picker, below their weekdays where it is one of
/// days. Those that are chosen share one printed ground in their row.
class StatsPickerGrid extends StatelessWidget {
  const StatsPickerGrid(
    this.picker,
    this.commands, {
    super.key,
    required this.form,
  });

  final StatsPicker picker;
  final StatsCommands commands;
  final PickerForm form;

  static const _belowWeekdays = 10.0;
  static const _belowCells = 10.0;

  /// The room beside the ground of one chosen cell of a day, and of another.
  static const _besideOneDay = 3.0;
  static const _besideOneOther = 5.0;

  @override
  Widget build(BuildContext context) {
    final height = form.rowHeight * math.max(1.0, textScaleOf(context));
    return Padding(
      padding: EdgeInsets.only(top: form.aboveCells, bottom: _belowCells),
      child: Column(
        children: [
          if (picker.weekdays.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: _belowWeekdays),
              child: Row(
                children: [
                  for (final weekday in picker.weekdays)
                    Expanded(child: Center(child: ChartText(weekday))),
                ],
              ),
            ),
          for (
            var first = 0;
            first < picker.cells.length;
            first += form.columns
          )
            _row(
              picker.cells.sublist(
                first,
                math.min(first + form.columns, picker.cells.length),
              ),
              height,
            ),
        ],
      ),
    );
  }

  /// The ground lies behind the cells, so that each is pressed over its whole
  /// height.
  Widget _row(List<StatsPickerCell> cells, double height) {
    final first = cells.indexWhere((cell) => cell.isChosen);
    final end = cells.lastIndexWhere((cell) => cell.isChosen) + 1;
    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (first >= 0) _ground(first, end, cells.length),
          Row(
            children: [
              for (final cell in cells)
                Expanded(
                  child: _Cell(cell, commands, form: form, height: height),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _ground(int first, int end, int length) {
    final beside = form == .days ? _besideOneDay : _besideOneOther;
    return Row(
      children: [
        if (first > 0) Spacer(flex: first),
        Expanded(
          flex: end - first,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: end - first == 1 ? beside : 0,
              vertical: form.chosenInset,
            ),
            child: const Slab(
              nearSecondPrint: true,
              seed: 13,
              child: SizedBox.expand(),
            ),
          ),
        ),
        if (end < length) Spacer(flex: length - end),
      ],
    );
  }
}

/// One day, month or year, with a mark below one that has listens. One to come
/// cannot be picked.
class _Cell extends StatelessWidget {
  const _Cell(
    this.cell,
    this.commands, {
    required this.form,
    required this.height,
  });

  final StatsPickerCell cell;
  final StatsCommands commands;
  final PickerForm form;
  final double height;

  static const _markSize = Size(14, 3);

  /// From the middle of the cell down to the mark.
  static const _markBelowMiddle = 12.0;

  @override
  Widget build(BuildContext context) => Pressable(
    enabled: !cell.isInFuture,
    minHeight: height,
    onTap: () => commands.pickPeriod(cell.date),
    builder: (context, _) => Semantics(
      button: true,
      selected: cell.isChosen,
      label: DateFormat(form.dateForm).format(cell.date),
      value: cell.hasListens ? 'has listens' : null,
      excludeSemantics: true,
      child: SizedBox(
        height: height,
        child: Stack(
          alignment: Alignment.center,
          children: [
            _label(context),
            if (cell.hasListens && !cell.isChosen)
              Positioned(
                top: height / 2 + _markBelowMiddle,
                width: _markSize.width,
                height: _markSize.height,
                child: ColoredBox(color: context.osml.color(.firstInk)),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _label(BuildContext context) {
    final body = context.osml.type(.body);
    if (cell.isChosen) {
      return SlabLabel(
        cell.label,
        style: body.copyWith(
          color: context.osml.color(.textInverse),
          fontWeight: FontWeight.w700,
        ),
      );
    }
    // A year with no listens stands back too; a day or a month does not.
    final isDim =
        cell.isInFuture ||
        cell.isOutside ||
        (form == .years && !cell.hasListens);
    return Text(
      cell.label,
      style: body.copyWith(
        color: context.osml.color(isDim ? .textDisabled : .text),
      ),
    );
  }
}
