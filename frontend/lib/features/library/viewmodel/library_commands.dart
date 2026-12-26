import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// What the user can do on the Library page. A command that the state does not
/// offer does nothing. So does one that plays, queues, downloads or deletes
/// while another of these is under way.
///
/// The id of a row is its `LibraryRow.id` on the tab that is shown.
abstract interface class LibraryCommands {
  /// Shows what [library] asks for from its top, whatever was shown: without a
  /// tab the albums for a pick and the artists otherwise. The search text and
  /// the picks are gone; each tab keeps its order.
  ///
  /// A Downloaded filter that is asked for is the user's own choice; without
  /// one it is on only while offline. A pick leaves it as it is for later.
  void openWith(OpenLibrary library);

  /// Shows [tab] from its top, in the order it had, with the same search text
  /// and filter. Does nothing for the tab that is shown.
  void pressTab(MediaKind tab);

  /// Orders the shown tab by [sort], one of `LibraryState.sorts`. The other
  /// tabs keep theirs.
  void chooseSort(LibrarySort sort);

  /// The search field now holds [text]. It counts once the typing pauses.
  void changeSearchText(String text);

  /// The search field holds [text], which counts at once.
  void submitSearchText(String text);

  /// Ends the search at once.
  void clearSearchText();

  /// Turns the Downloaded filter on or off. A pick does not offer it.
  void pressDownloaded();

  /// Plays every track of the shown list in its order, those not read yet too.
  void pressPlayAll();

  /// Plays the tracks of [pressPlayAll] in a random order.
  void pressShuffleAll();

  /// Plays every track of the library in a random order, whatever the page
  /// shows; offline every one that is on this device.
  void pressShuffleLibrary();

  /// Plays the artist [id], whatever the search text; with the Downloaded
  /// filter on only what is on this device of them.
  void pressPlayArtist(String id);

  /// Plays the tracks of [pressPlayArtist] in a random order.
  void pressShuffleArtist(String id);

  /// Syncs the library. Completes when that sync is over.
  Future<void> pressRefresh();

  /// Opens the settings.
  void pressSettings();

  /// Presses the button for [action] on the card that stands in place of the
  /// rows.
  void pressAction(PageAction action);

  /// Reads the shown list again after a failed read. Its rows stay meanwhile.
  void retry();

  /// Asks for more rows. Ignored until the rows asked for before are there,
  /// after the last row and after a failed read. While [retry] reads again, the
  /// request waits for the answer.
  void loadMore();

  /// Starts select mode, or ends it with nothing picked. The answer of an
  /// action that is under way then no longer matters to the selection. Does
  /// nothing in a pick.
  void pressSelect();

  /// Plays what is picked, each track once: the artists, the albums, the
  /// singles and then the tracks, those of a tab in the order it shows them and
  /// then those it does not show. With the Downloaded filter on, an artist or
  /// album is only what is on this device of it. Select mode ends once that is
  /// accepted.
  void pressPlaySelected();

  /// Takes what [pressPlaySelected] takes, and ends select mode as it does.
  void pressPlaySelectedNext();

  /// Takes what [pressPlaySelected] takes, and ends select mode as it does.
  void pressAddSelectedToQueue();

  /// Asks first, through the active prompt. Select mode ends once the downloads
  /// are deleted.
  void pressDeleteSelectedDownloads();

  /// Turns the filter of the pick on or off. The picks stay; with it on an
  /// artist or album is only those of its tracks that pass it.
  void pressPickFilter();

  /// Downloads what is picked in the default quality. The pick ends once the
  /// downloads are queued, with the Downloaded filter as it was before.
  void pressDownloadPicked();

  /// Asks for a quality and downloads what is picked in that one. The pick ends
  /// as with [pressDownloadPicked], and stays when no quality is chosen.
  void pressDownloadPickedQuality();

  /// Opens the conversion of the picked tracks, and ends the pick.
  void pressConvertPicked();

  /// Ends the pick with nothing picked. The answer of an action that is under
  /// way then no longer matters to it.
  void pressCancelPick();

  /// Opens the page of the artist or album [id], or plays the shown list from
  /// the track or single [id]. In select mode and in a pick it picks the row
  /// [id] or takes the pick back, but not while an action is under way, and
  /// never one of `LibraryState.onDeviceIds`.
  void tapRow(String id);

  /// Opens the item menu of the row [id] at [anchor].
  void longPressRow(String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void rightClickRow(String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void pressRowMore(String id, Rect anchor);

  /// Play next or Add to queue for the row [id], which it offers while the
  /// pointer is over it; with the Downloaded filter on only what is on this
  /// device of it. Any other [action] does nothing.
  void pressRowAction(String id, ItemActionKind action);

  /// Downloads the track or single [id] in the default quality.
  void pressRowDownload(String id);
}
