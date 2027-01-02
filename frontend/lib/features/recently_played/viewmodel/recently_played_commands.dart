import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/media_kind.dart';

/// What the user, or the page around a section, can do with the lists of one
/// place. A command that the state does not offer does nothing. So does one
/// that plays or queues while another of these is under way, and one for a row
/// that is not shown.
///
/// A row is named by the kind of its list and its `LibraryRow.id`: an artist
/// and an album can have the same id, and a single is in two lists.
abstract interface class RecentlyPlayedCommands {
  /// Takes a new snapshot of every kind of the place, without a sync. As many
  /// rows as were loaded are read again, and the lists stay where they are.
  void takeSnapshot();

  /// Turns the filter of a section on or off, as that of the page it stands on.
  /// Does nothing on a page of its own, or when the filter is so already.
  void setDownloadedOnly(bool value);

  /// Turns the filter of a page on or off, also offline. Does nothing on a
  /// section.
  void pressDownloaded();

  /// Syncs the library and the listening history and, once both have ended,
  /// well or not, does what [takeSnapshot] does. Does nothing while a sync it
  /// started is running. Completes when the sync has ended.
  Future<void> pressRefresh();

  /// Opens the settings.
  void pressSettings();

  /// Plays everything the lists of a page stand for, in their order, with the
  /// rows that are not read or not shown too. When a snapshot has expired
  /// nothing plays, the user is told, and [takeSnapshot] follows. Does nothing
  /// on a section.
  void pressPlay();

  /// Plays what [pressPlay] plays in a random order.
  void pressShuffle();

  /// Opens the page with everything of [kind] from the page of short sections,
  /// and that page from a section elsewhere. Each takes the filter of this
  /// place along, unless only being offline turned that on. Does nothing on a
  /// page of one kind, or for a kind it has not.
  void pressSeeAll(MediaKind kind);

  /// Reads again every list that could not be read, from where it failed. The
  /// rows stay meanwhile.
  void retry();

  /// Asks for more rows of the one list of the place. Asking again before they
  /// are there brings no more of them, and after a failed read only [retry]
  /// reads. When a new snapshot is taken meanwhile, they follow its rows. Does
  /// nothing after the last row and on the page of short sections.
  void loadMore();

  /// Opens the page of the artist or album [id], or plays the one track or
  /// single [id].
  void tapRow(MediaKind kind, String id);

  /// Opens the item menu of the row [id] at [anchor].
  void longPressRow(MediaKind kind, String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void rightClickRow(MediaKind kind, String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void pressRowMore(MediaKind kind, String id, Rect anchor);

  /// Play next or Add to queue for the row [id], which it offers while the
  /// pointer is over it; with the filter on only what is on this device of it.
  /// Any other [action] does nothing.
  void pressRowAction(MediaKind kind, String id, ItemActionKind action);
}
