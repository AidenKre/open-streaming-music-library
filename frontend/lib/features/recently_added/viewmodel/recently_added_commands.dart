import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// What the user can do on a page of what was added lately and in Home's
/// section of it. A command that the state does not offer does nothing. So does
/// one that plays, queues or downloads while another of these is under way.
///
/// A row is named by the kind of the list it stands in and its `LibraryRow.id`:
/// a single stands in two sections of All.
abstract interface class RecentlyAddedCommands {
  /// Shows [tab], or All when it is null, from its top, in the order it had and
  /// with the same filter. Only on a page.
  void pressTab(MediaKind? tab);

  /// Shows the tab of the section [kind] of All.
  void pressSeeAll(MediaKind kind);

  /// Orders the shown tab by [sort], one of `RecentlyAddedList.sorts`. The
  /// other tabs keep theirs, and All is always the newest first.
  void chooseSort(LibrarySort sort);

  /// Turns the Downloaded filter of a page on or off.
  void pressDownloaded();

  /// Gives Home's section the Downloaded filter of Home. Not for a page, which
  /// has its own.
  void setDownloadedOnly(bool value);

  /// Plays the whole shown list in its order, those not read yet too; on All
  /// the list of tracks.
  void pressPlayAll();

  /// Plays the tracks of [pressPlayAll] in a random order.
  void pressShuffleAll();

  /// Syncs the library. Completes when the sync has ended.
  Future<void> pressRefresh();

  /// Opens Settings, where a device whose server was restored can be reset.
  void pressSettings();

  /// Reads again what could not be read. The rows stay meanwhile.
  void retry();

  /// Asks for more rows of the shown tab. Ignored until the rows asked for
  /// before are there, after the last row and after a failed read. While
  /// [retry] reads again, the request waits for the answer.
  void loadMore();

  /// Opens the page of the artist or album, or plays the whole list of [kind]
  /// from the track or single, in the order that is shown.
  void tapRow(MediaKind kind, String id);

  /// Opens the item menu of the row at [anchor].
  void longPressRow(MediaKind kind, String id, Rect anchor);

  /// Opens the item menu of the row at [anchor].
  void rightClickRow(MediaKind kind, String id, Rect anchor);

  /// Opens the item menu of the row at [anchor].
  void pressRowMore(MediaKind kind, String id, Rect anchor);

  /// Play next or Add to queue for the row, which it offers while the pointer
  /// is over it; with the Downloaded filter on only what is on this device of
  /// it. Any other [action] does nothing.
  void pressRowAction(MediaKind kind, String id, ItemActionKind action);

  /// Downloads the track or single in the default quality.
  void pressRowDownload(MediaKind kind, String id);
}
