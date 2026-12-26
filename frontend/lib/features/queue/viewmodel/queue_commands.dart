import 'dart:ui' show Rect;

abstract interface class QueueDockCommands {
  /// Opens the docked panel, or closes it.
  void toggleDocked();
}

/// What the user can do with the queue, in each of its places.
abstract interface class QueueCommands implements QueueDockCommands {
  /// Tells what is on screen, while the list scrolls and after it was laid out
  /// anew: the entry [entryId] is the first that shows, scrolled [offset] past
  /// its top, and [lastEntryId] is the last. Nobody is told of a state that
  /// differs only by this.
  void reportTop(int entryId, double offset, {required int lastEntryId});

  /// Reads the page of rows before the first, and does nothing while it is
  /// being read, after it failed, and when there is none.
  void loadBefore();

  /// As [loadBefore], after the last row.
  void loadAfter();

  /// Repeats the read that failed.
  void retry();

  /// Plays from the entry [entryId], also when its row cannot play: the player
  /// then goes on to one that can.
  void tapRow(int entryId);

  /// Takes the entry [entryId] out of the queue, unless it is the current one.
  void removeRow(int entryId);

  /// Opens the item menu of the entry [entryId] at [anchor].
  void longPressRow(int entryId, Rect anchor);

  /// Opens the item menu of the entry [entryId] at [anchor].
  void rightClickRow(int entryId, Rect anchor);

  /// Takes out the tracks added by hand that are still to come, and offers Undo
  /// in a toast.
  void pressClear();
}
