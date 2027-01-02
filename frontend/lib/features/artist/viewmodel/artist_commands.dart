import 'dart:ui' show Rect;

import 'package:frontend/features/artist/viewmodel/artist_state.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/library_sort.dart';

/// What the user can do on an artist's page. A command that the state does not
/// offer does nothing. So does one that plays, queues or downloads while
/// another of these is under way, and one for a row that is not shown.
///
/// The id of a row is its `LibraryRow.id`.
abstract interface class ArtistCommands {
  /// Shows the full list of [section] in place of what is shown, in the order
  /// it had last.
  void setSection(ArtistSection section);

  /// Orders the full list that is shown by [sort], one of its section's
  /// `sorts`. The other lists and the overview keep their order.
  void setSort(LibrarySort sort);

  /// Goes from a full list to the overview and returns true. Returns false on
  /// the overview, where Back leaves the page.
  bool pressBack();

  /// Plays the artist or, in a full list, that list in its order, with the
  /// rows not read yet too.
  void pressPlay();

  /// Plays what [pressPlay] plays in a random order.
  void pressShuffle();

  /// Opens the item menu of the artist at [anchor].
  void pressMore(Rect anchor);

  /// Syncs the library. Completes when that sync is over.
  Future<void> pressRefresh();

  /// Opens the settings.
  void pressSettings();

  /// Reads again what could not be read. The rows stay meanwhile.
  void retry();

  /// Asks for more rows of the full list. Ignored until the rows asked for
  /// before are there, after the last row and after a failed read. While
  /// [retry] reads again, the request waits for the answer.
  void loadMore();

  /// Opens the page of the album [id].
  void pressAlbum(String id);

  /// Plays the album [id] in its own order. While the current track is of this
  /// album, playback goes on where it was paused; an album that has played to
  /// its end starts from its first track.
  void pressPlayAlbum(String id);

  /// Pauses the album [id] while it is heard.
  void pressPauseAlbum(String id);

  /// Plays the whole list of [section] from the track [id], in the order that
  /// is shown. A single stands in two sections of the overview.
  void tapTrack(ArtistSection section, String id);

  /// Opens the item menu of the row [id] at [anchor].
  void longPressRow(String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void rightClickRow(String id, Rect anchor);

  /// Opens the item menu of the row [id] at [anchor].
  void pressRowMore(String id, Rect anchor);

  /// Play next or Add to queue for the row [id], which it offers while the
  /// pointer is over it. Any other [action] does nothing.
  void pressRowAction(String id, ItemActionKind action);

  /// Downloads the track [id] in the default quality.
  void pressRowDownload(String id);
}
