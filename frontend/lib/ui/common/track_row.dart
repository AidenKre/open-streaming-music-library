import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/design/tick_box.dart';

import 'row_action.dart';
import 'row_press.dart';
import 'track_row_face.dart';
import 'track_row_words.dart';

/// A column of a list of [TrackRow]s, after the one of the titles.
enum TrackColumn {
  artist,
  album,

  /// How the tracks stand: 'Playing', 'Saved', 'Converting', and Download.
  state,
}

/// One track of a list.
///
/// On a compact layout it has two lines: the title, and under it what else is
/// known. What is not given is left out. All of it stands in one line on a
/// wider layout, in the [columns] of its list, but for a row with a [cover] in
/// a list without a column of names.
///
/// A title that is too long scrolls while the track [isPlaying] and while the
/// row is hovered or focused; any other is cut with '…'.
///
/// Its buttons are, from left to right: Download, the [actions] while the row
/// is hovered or the keyboard focus is in it, and '...'. Download keeps its
/// place when the actions come; in one line where they have no room after it,
/// they stand before it, over the title and the names. On a compact layout
/// '...' is the only button, and with a [tickBox] there is none. A press on a
/// button is not a tap on the row.
///
/// With [onRemove] it is a row of a queue: an x is its only button and always
/// stands at the end, and the track is one that can be gone to even while it
/// cannot play.
///
/// A screen reader finds the row as one item that says its title and all it
/// shows, with the action 'More actions' where there is an [onLongPress], and
/// each button as an item of its own.
class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.id,
    this.number,
    this.cover,
    required this.title,
    this.artist,
    this.album,
    this.columns = const {TrackColumn.state},
    this.length,
    this.detail,
    this.factsBeside = false,
    this.isPlaying = false,
    this.isNext = false,
    this.download = const NotDownloaded(),
    this.isConverting = false,
    this.unsupportedCodec,
    this.canPlay = true,
    this.tickBox,
    this.ruled = false,
    this.actions = const [],
    this.alwaysShowsMore = true,
    required this.onTap,
    this.onLongPress,
    this.onRightClick,
    this.onMore,
    this.onDownload,
    this.onRemove,
  }) : assert(
         onRemove == null || (cover != null && onMore == null),
         'A row of a queue has a cover, and its x stands where "..." would.',
       );

  /// What the callbacks are given. Never shown.
  final String id;

  /// Its place on the album or in the queue. In a row with [onRemove] its room
  /// stays without one.
  final int? number;

  /// The picture, in a square that the row sizes. It is not spoken.
  final Widget? cover;

  /// As a person reads it: a track without a title has its stand-in here.
  final String title;

  final String? artist;

  /// On a compact layout it is shown only where there is no [artist].
  final String? album;

  /// Which columns the rows of the list have in one line, the same for all of
  /// them, so that they line up. The cell of what this track does not have is
  /// empty. Without a [cover] an [artist] or [album] needs its column. Without
  /// [TrackColumn.state] the line only speaks how the track stands and has no
  /// Download.
  final Set<TrackColumn> columns;

  final Duration? length;

  /// What the page has to say of the track: 'last week', 'Added 3 Dec'. It
  /// stands before [length].
  final String? detail;

  /// Whether [detail] and [length] stand at the right end on every layout, also
  /// while it [isPlaying], which their ink shows then. The [artist] and the
  /// [album] stand together under the title, and how the track stands, such as
  /// 'Converting', is only spoken. For a row with a [cover] on two lines, in a
  /// list that is about these facts.
  final bool factsBeside;

  /// Whether it is the current track. It then has moving bars, which stand
  /// still where `OsmlMotion` does not allow motion. A row without a [cover] on
  /// a compact layout has none.
  final bool isPlaying;

  /// Whether it plays after the current track: marked 'NEXT', unless it
  /// [isPlaying] itself. In a queue, with a [number] and a [cover], the ink of
  /// the number and the weight of the title mark it instead.
  final bool isNext;

  /// Shown as 'Waiting', 'Downloading 45%', 'Saved · 192 kbps' or 'Damaged'.
  /// Progress and quality are left out while they are unknown. A compact layout
  /// has no room for the quality, and in a wide row with a [cover] and no
  /// [number] a saved track is 'Downloaded'. While it [isPlaying], that it is
  /// saved is only spoken, and so it is in a line of [columns] with a
  /// [tickBox].
  final RowDownload download;

  /// Shown as 'Converting'.
  final bool isConverting;

  /// The codec this device cannot decode, named as a person reads it; null when
  /// it can. Shown as `unsupportedCodecLabel`, which gives its
  /// `unsupportedCodecExplanation` under a pointer and to a screen reader.
  final String? unsupportedCodec;

  /// Whether the track can play now. One that cannot is dimmed and reports no
  /// tap, but its menu still opens. With a [tickBox] it does report a tap, for
  /// it can be picked, and so it does with [onRemove].
  final bool canPlay;

  /// The box at its start while the user picks tracks; null at other times. A
  /// press on it is a tap on the row. A ticked row has the selected look; one
  /// that cannot be picked is dimmed and reports no tap.
  final TickBoxLook? tickBox;

  /// Whether a thin rule runs below it on a layout that is not compact.
  final bool ruled;

  final List<RowAction> actions;

  /// Whether '...' always stands there, as
  /// `Capabilities.showsRowMenuButtonAlways` answers it. When false it comes
  /// only while the row is hovered or focused.
  final bool alwaysShowsMore;

  final ValueChanged<String> onTap;

  /// Called for a long press, after which no tap is reported, and for the
  /// screen reader's 'More actions'.
  final RowMenuCallback? onLongPress;

  /// Called for a right-click, and for the menu key and Shift+F10.
  final RowMenuCallback? onRightClick;

  /// Called for '...'. Without it there is no '...'.
  final RowMenuCallback? onMore;

  /// Called for Download, or for 'Download again' where the [download] is
  /// damaged. Null when it is not offered. While the track [isPlaying], only
  /// 'Download again' is shown.
  final ValueChanged<String>? onDownload;

  /// Called for the x, which takes the track out of its list.
  final ValueChanged<String>? onRemove;

  @override
  Widget build(BuildContext context) {
    assert(
      cover != null || artist == null || columns.contains(TrackColumn.artist),
      'The list of "$title" has no column for artists.',
    );
    assert(
      cover != null || album == null || columns.contains(TrackColumn.album),
      'The list of "$title" has no column for albums.',
    );
    return RowPress(
      id: id,
      spokenText: spokenText,
      tickBox: tickBox,
      takesTap: tickBox?.canBePicked ?? (canPlay || onRemove != null),
      actions: actions,
      onTap: onTap,
      onLongPress: onLongPress,
      onRightClick: onRightClick,
      onMore: onMore,
      builder: (input) => TrackRowFace(this, input),
    );
  }
}
