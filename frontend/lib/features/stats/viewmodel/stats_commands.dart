import 'dart:ui' show Rect;

import 'package:frontend/features/stats/viewmodel/period_commands.dart';
import 'package:frontend/models/item_kind.dart';

/// What the user can do on the statistics page, beside the period commands.
///
/// A row is named by its kind and its `StatsRow.id`.
abstract interface class StatsCommands implements PeriodCommands {
  /// Plays the track, and nothing after it, or opens the album or artist.
  void tapRow(ItemKind kind, String id);

  /// Opens the item menu of the row at [anchor].
  void longPressRow(ItemKind kind, String id, Rect anchor);

  /// Opens the item menu of the row at [anchor].
  void rightClickRow(ItemKind kind, String id, Rect anchor);

  /// Opens the ranking of [kind] for the period on screen.
  void pressSeeAll(ItemKind kind);

  /// Reads the period that could not be read again.
  void retry();
}
