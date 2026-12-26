import 'package:frontend/models/duplicate_pair_status.dart';

/// What the user does on the Possible duplicates page. A command that takes a
/// pair is given `DuplicatePair.id`, and does nothing when that pair is not the
/// one on screen any more.
abstract interface class DuplicatesCommands {
  /// Shows the first pair of the list [filter].
  void setFilter(DuplicatePairStatus filter);

  /// Does nothing without `DuplicatesState.canGoPrevious`.
  void pressPrevious();

  /// Does nothing without `DuplicatesState.canGoNext`.
  void pressNext();

  /// Moves a pair of the Open list to Dismissed. A toast offers to undo it.
  void pressSetAside(String id);

  /// Moves a pair of the Dismissed list to Open.
  void pressRestore(String id);

  /// Syncs the library, and then reads the page again. Completes when the sync
  /// has ended.
  Future<void> pressRefresh();

  /// Asks again for what could not be read.
  void retry();

  /// Opens the settings, where this device can be reset.
  void pressSettings();
}
