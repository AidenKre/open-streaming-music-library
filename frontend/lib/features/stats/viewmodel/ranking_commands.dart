import 'dart:ui' show Rect;

import 'package:frontend/features/stats/viewmodel/period_commands.dart';

/// What the user can do on a ranking. A row is named by its `RankingRow.id`.
abstract interface class RankingCommands implements PeriodCommands {
  /// Plays all that the whole ranking holds, in its order.
  void pressPlay();

  /// The same from a random track, in a random order.
  void pressShuffle();

  /// Reads the next rows of the same snapshot.
  void loadMore();

  /// Reads again what could not be read.
  void retry();

  /// Plays the track, and nothing after it, or opens the album or artist.
  void tapRow(String id);

  /// Plays the track, album or artist of the row.
  void pressRowPlay(String id);

  /// Opens the item menu of the row at [anchor].
  void longPressRow(String id, Rect anchor);

  /// Opens the item menu of the row at [anchor].
  void rightClickRow(String id, Rect anchor);
}
