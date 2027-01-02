import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';

/// What the user can do on the Search page and on each of its See all pages. A
/// command that the state does not offer does nothing. So does one that plays,
/// queues or downloads while another of these is under way.
///
/// The id of a row is its `LibraryRow.id` in the shown list of its kind.
abstract interface class SearchListCommands {
  /// Turns the page's own Downloaded filter on or off.
  void pressDownloaded();

  /// Syncs the library, and then reads what is shown again.
  Future<void> pressRefresh();

  /// Opens the settings.
  void pressSettings();

  /// Presses the button for [action] on the card that stands in place of the
  /// rows.
  void pressAction(PageAction action);

  /// Reads again what could not be read. The rows stay meanwhile.
  void retry();

  /// Opens the page of the artist or album [id], or plays from the track or
  /// single [id] on: the rows of its section on the Search page, the whole list
  /// on a See all page.
  void tapRow(MediaKind kind, String id);

  /// Opens the item menu of the row [id] at [anchor].
  void longPressRow(MediaKind kind, String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void rightClickRow(MediaKind kind, String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void pressRowMore(MediaKind kind, String id, Rect anchor);

  /// Play next or Add to queue for the row [id], which it offers while the
  /// pointer is over it; with the Downloaded filter on only what is on this
  /// device of it. Any other [action] does nothing.
  void pressRowAction(MediaKind kind, String id, ItemActionKind action);

  /// Downloads the track or single [id] in the default quality.
  void pressRowDownload(MediaKind kind, String id);
}

abstract interface class SearchCommands implements SearchListCommands {
  /// The search field now holds [text]. It counts once the typing pauses.
  void changeSearchText(String text);

  /// The search field holds [text], which counts at once.
  void submitSearchText(String text);

  /// Ends the search at once.
  void clearSearchText();

  /// Opens the page with all matches of [kind].
  void pressSeeAll(MediaKind kind);
}

abstract interface class SearchSeeAllCommands implements SearchListCommands {
  /// Plays every match in the order of the page, those not read yet too.
  void pressPlayAll();

  /// Plays the tracks of [pressPlayAll] in a random order.
  void pressShuffleAll();

  /// Asks for more rows. Ignored until the rows asked for before are there,
  /// after the last row and after a failed read. While [retry] reads again, the
  /// request waits for the answer.
  void loadMore();
}
