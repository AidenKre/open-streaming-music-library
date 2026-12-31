import 'package:frontend/features/stats/viewmodel/period_state.dart';
import 'package:frontend/features/stats/viewmodel/stats_picker_page.dart';
import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/first_weekday.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/services/capabilities.dart';

/// [period] as the buttons over a page name it, on [today]. Null for all time.
StatsPeriod? periodShown(
  StatsFrame frame,
  LocalPeriodRange? period, {
  required DateTime today,
  required int firstWeekday,
}) {
  if (period == null) return null;
  final current = frame.periodOf(today, firstWeekday: firstWeekday)!;
  return StatsPeriod(
    title: period.title,
    shortTitle: period.shortTitle,
    canGoNext: period.firstDate.isBefore(current.firstDate),
    canGoToCurrent: period != current,
  );
}

/// The frame, the period and the picker of a view model, and the commands that
/// change them.
mixin PeriodChoosing<S extends PeriodState> on ViewModel<S> {
  StatsFrame _frame = StatsFrame.month;

  /// Null for all time.
  LocalPeriodRange? _period;

  /// Null while the picker is closed.
  StatsPickerPage? _pickerPage;

  StatsFrame get frame => _frame;

  LocalPeriodRange? get period => _period;

  StatsPickerPage? get pickerPage => _pickerPage;

  /// The range of what is on screen.
  StatsRange get range => _period ?? const LocalAllTimeRange();

  int get firstWeekday =>
      firstWeekdayOfLocale(ref.read(capabilitiesProvider).localeName);

  DateTime get today;

  /// Has what is on screen read for the new [range].
  void onPeriodChanged();

  /// Begins on [frame] and [period], before anything is read.
  void startOn(StatsFrame frame, LocalPeriodRange? period) {
    _frame = frame;
    _period = period;
  }

  LocalPeriodRange? periodOf(StatsFrame frame, DateTime date) =>
      frame.periodOf(date, firstWeekday: firstWeekday);

  void _goTo(StatsFrame frame, LocalPeriodRange? period) {
    _pickerPage = null;
    if (frame != _frame || period != _period) {
      _frame = frame;
      _period = period;
      onPeriodChanged();
    }
    ref.invalidateSelf();
  }

  void setFrame(StatsFrame frame) {
    if (frame == state.frame) return;
    final now = today;
    final last = _period?.lastDate ?? now;
    _goTo(frame, periodOf(frame, last.isBefore(now) ? last : now));
  }

  void pressPrevious() {
    if (_period case final period?) _goTo(_frame, period.previous);
  }

  void pressNext() {
    if (state.period?.canGoNext ?? false) _goTo(_frame, _period!.next);
  }

  void pressCurrentPeriod() {
    if (state.period?.canGoToCurrent ?? false) {
      _goTo(_frame, periodOf(_frame, today));
    }
  }

  void pressPeriod() {
    if (_period case final period?) {
      _turnPicker(StatsPickerPage.of(_frame, period, today: today));
    }
  }

  void _turnPicker(StatsPickerPage? page) {
    _pickerPage = page;
    ref.invalidateSelf();
  }

  void closePicker() => _turnPicker(null);

  void pressPickerPrevious() {
    if (_pickerPage case final page?) _turnPicker(page.previous);
  }

  void pressPickerNext() {
    if (state.picker?.canGoNext ?? false) _turnPicker(_pickerPage!.next);
  }

  void pickPeriod(DateTime date) {
    final cells = state.picker?.cells ?? const [];
    if (cells.any((cell) => cell.date == date && !cell.isInFuture)) {
      _goTo(_frame, periodOf(_frame, date));
    }
  }
}
