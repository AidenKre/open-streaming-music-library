/// The commands of a page that shows the listening history of a period: the
/// frame, the period, its picker and Refresh. A command that the state does not
/// offer does nothing.
library;

import 'package:frontend/models/stats_period.dart';

abstract interface class PeriodCommands {
  /// Shows the period of [frame] that holds the last day on screen, or today
  /// when that is on screen or before it.
  void setFrame(StatsFrame frame);

  void pressPrevious();

  void pressNext();

  /// Goes to the period that holds today, from the page or from the picker.
  void pressCurrentPeriod();

  /// Opens the period picker where the shown period is.
  void pressPeriod();

  void closePicker();

  void pressPickerPrevious();

  void pressPickerNext();

  /// Shows the period that holds [date], the date of a cell of the picker, and
  /// closes the picker.
  void pickPeriod(DateTime date);

  /// Syncs the library, then reads the page again. It stays as it is when the
  /// sync does not end well. Completes once the sync has ended; pressed again
  /// until then it starts no second one.
  Future<void> pressRefresh();

  /// Opens the settings, where a device whose server was restored can be reset.
  void pressSettings();
}
