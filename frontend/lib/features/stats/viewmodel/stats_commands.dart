import 'dart:ui' show Rect;

import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/stats_period.dart';

/// What the user can do on the statistics page. A command that the state does
/// not offer does nothing.
///
/// A row is named by its kind and its `StatsRow.id`.
abstract interface class StatsCommands {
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

  /// Plays the track, and nothing after it, or opens the album or artist.
  void tapRow(ItemKind kind, String id);

  /// Opens the item menu of the row at [anchor].
  void longPressRow(ItemKind kind, String id, Rect anchor);

  /// Opens the item menu of the row at [anchor].
  void rightClickRow(ItemKind kind, String id, Rect anchor);

  /// Opens the ranking of [kind] for the period on screen.
  void pressSeeAll(ItemKind kind);

  /// Syncs the library, then takes the numbers again. They stay as they are
  /// when the sync does not end well. Completes once the sync has ended;
  /// pressed again until then it starts no second one.
  Future<void> pressRefresh();

  /// Opens the settings, where a device whose server was restored can be reset.
  void pressSettings();

  /// Reads the period that could not be read again.
  void retry();
}
