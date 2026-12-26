import 'dart:ui' show Rect;

import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';

/// What the user can do on an album's page. A command that the state does not
/// offer does nothing. So does one that plays, queues, downloads or deletes
/// while another of these is under way.
abstract interface class AlbumCommands {
  /// Plays the album or, in select mode, the selected tracks in the album's
  /// order; nothing while none of them can play.
  void pressPlay();

  /// Plays the album shuffled. Does nothing in select mode.
  void pressShuffle();

  /// Takes what [pressPlay] takes.
  void pressPlayNext();

  /// Takes what [pressPlay] takes.
  void pressAddToQueue();

  /// Downloads the missing tracks in the default quality.
  void pressDownload();

  /// Asks first, through the active prompt.
  void pressDeleteDownloads();

  /// Starts select mode, or ends it with nothing selected.
  void pressSelect();

  /// Opens the album's artist.
  void pressArtist();

  /// Opens Get info of the album.
  void pressGetInfo();

  /// Opens the item menu of the album at [anchor].
  void pressMore(Rect anchor);

  /// Syncs the library. Completes once that has ended, however it did; pressed
  /// again until then it starts no second sync.
  Future<void> pressRefresh();

  /// Opens the settings.
  void pressSettings();

  /// Reads again what could not be read. The rows stay meanwhile.
  void retry();

  /// Asks for more rows. Ignored until the rows asked for before are there,
  /// after the last row and after a failed read. While [retry] reads again, the
  /// request waits for the answer.
  void loadMore();

  /// Plays the album from the track [id], or selects or unselects the track in
  /// select mode, where one that cannot play now can be selected too.
  void tapRow(String id);

  /// Opens the item menu of the track [id] at [anchor].
  void longPressRow(String id, Rect anchor);

  /// Opens the item menu of the track [id] at [anchor].
  void rightClickRow(String id, Rect anchor);

  /// Opens the item menu of the track [id] at [anchor].
  void pressRowMore(String id, Rect anchor);

  /// Play next or Add to queue for the track [id], which a row offers while the
  /// pointer is over it. Any other [action] does nothing.
  void pressRowAction(String id, ItemActionKind action);

  /// Downloads the track [id] in the default quality.
  void pressRowDownload(String id);
}
