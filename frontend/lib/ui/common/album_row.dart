import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/design/tick_box.dart';

import 'album_row_face.dart';
import 'collection_words.dart';
import 'row_action.dart';
import 'row_press.dart';

/// One album of a list: its cover, its title in one line, and under it what
/// else is known. What is not given is left out.
///
/// On a layout that is not compact it has its buttons at the right end: the
/// [actions] while the row is hovered or the keyboard focus is in it, and then
/// '...'. On a compact layout '...' is the only one, and with a [tickBox] there
/// is none. A press on a button is not a tap on the row.
///
/// A screen reader finds the row as one item, 'Album, White Room, Mira Velde,
/// 2025', with the action 'More actions' where there is an [onLongPress], and
/// each button as an item of its own.
class AlbumRow extends StatelessWidget {
  const AlbumRow({
    super.key,
    required this.id,
    required this.cover,
    required this.title,
    this.facts = const [],
    this.detail,
    this.isPlaying = false,
    this.download = const CollectionNotDownloaded(),
    this.canPlay = true,
    this.tickBox,
    this.ruled = false,
    this.actions = const [],
    this.alwaysShowsMore = true,
    required this.onTap,
    this.onLongPress,
    this.onRightClick,
    this.onMore,
  });

  /// What the callbacks are given. Never shown.
  final String id;

  /// The picture, in a square that the row sizes, turns a little and tapes. It
  /// is not spoken.
  final Widget cover;

  /// As a person reads it: an album without a title has its stand-in here.
  final String title;

  /// What is known of it, typed under the [title] with dots between: its
  /// artist, '2025', '11 tracks'. They are cut where there is no room for all.
  final List<String> facts;

  /// What the page has to say of it: 'Added today'. It stands at the right of
  /// the row, and on a compact layout after the [facts].
  final String? detail;

  /// Whether the current track is on it. Its tape is then in the first ink, and
  /// it has moving bars; where there is room beside its lines, also the word
  /// 'Playing'.
  final bool isPlaying;

  /// Shown as 'Downloaded', on a compact layout 'Saved', or as '3/12'. While
  /// the counts are not known, that is 'Downloading'. It is never cut: the
  /// [facts] give way.
  final CollectionDownload download;

  /// Whether anything on it can play now. A row where nothing can is dimmed and
  /// still opens. The [actions] say for themselves whether they are off.
  final bool canPlay;

  /// The box at its start while the user picks albums; null at other times. A
  /// press on it is a tap on the row. A ticked row has the selected look; one
  /// that cannot be picked is dimmed and reports no tap.
  final TickBoxLook? tickBox;

  /// Whether a thin rule runs below it, from the title on, on a layout that is
  /// not compact.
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

  @override
  Widget build(BuildContext context) => RowPress(
    id: id,
    spokenText: spokenCollection(
      kind: 'Album',
      name: title,
      facts: [...facts, ?detail],
      isPlaying: isPlaying,
      download: download,
      canPlay: canPlay,
    ),
    tickBox: tickBox,
    takesTap: tickBox?.canBePicked ?? true,
    actions: actions,
    onTap: onTap,
    onLongPress: onLongPress,
    onRightClick: onRightClick,
    onMore: onMore,
    builder: (input) => AlbumRowFace(this, input),
  );
}
