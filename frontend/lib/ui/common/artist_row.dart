import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/design/tick_box.dart';

import 'artist_row_face.dart';
import 'collection_words.dart';
import 'row_action.dart';
import 'row_press.dart';

/// One artist of a list: the picture, the name, and under it what else is
/// known. What is not given is left out.
///
/// The [name] has a line of its own over the facts and the play buttons, as
/// wide as the row leaves beside the picture and '...'. It goes on in a second
/// line and is cut with '…' after that.
///
/// Play and Shuffle are two round buttons with only a sign, 48 pixels each, at
/// the right of the facts. They always stand there. On a layout that is not
/// compact the row also has its [actions] while it is hovered or the keyboard
/// focus is in it. '...' comes last. With a [tickBox] there is no button. A
/// press on a button is not a tap on the row.
///
/// A screen reader finds the row as one item, 'Artist, Mira Velde, 5 albums',
/// with the action 'More actions' where there is an [onLongPress], and each
/// button as an item of its own: 'Play Mira Velde', 'Shuffle Mira Velde'.
class ArtistRow extends StatelessWidget {
  const ArtistRow({
    super.key,
    required this.id,
    required this.cover,
    required this.name,
    this.factLines = const [],
    this.detail,
    this.isPlaying = false,
    this.download = const CollectionNotDownloaded(),
    this.canPlay = true,
    this.tickBox,
    this.ruled = false,
    this.actions = const [],
    this.alwaysShowsMore = true,
    required this.onTap,
    this.onPlay,
    this.onShuffle,
    this.onLongPress,
    this.onRightClick,
    this.onMore,
  });

  /// What the callbacks are given. Never shown.
  final String id;

  /// The picture, already round, in a box that the row sizes and rings with
  /// dots. It is not spoken.
  final Widget cover;

  final String name;

  /// At most two lines, each as it is typed: '5 albums · 7 singles'. One that
  /// is too long is cut.
  final List<String> factLines;

  /// What the page has to say of them: 'Added today'. It stands at the right of
  /// the name, and on a compact layout, or where it has no room there, after
  /// the [factLines].
  final String? detail;

  /// Whether the current track is one of theirs. The ring round the picture is
  /// then in the first ink, and the row has moving bars.
  final bool isPlaying;

  /// Shown after the last of the [factLines] as 'Downloaded', on a compact
  /// layout 'Saved', or as '3/12'. While the counts are not known, that is
  /// 'Downloading'. It is never cut: the facts give way.
  final CollectionDownload download;

  /// Whether anything of theirs can play now. A row where nothing can is dimmed
  /// and its play buttons are off, and it still opens. The [actions] say for
  /// themselves whether they are off.
  final bool canPlay;

  /// The box at its start while the user picks artists; null at other times. A
  /// press on it is a tap on the row. A ticked row has the selected look; one
  /// that cannot be picked is dimmed and reports no tap.
  final TickBoxLook? tickBox;

  /// Whether a thin rule runs below it, as wide as what the row shows.
  final bool ruled;

  final List<RowAction> actions;

  /// Whether '...' always stands there, as
  /// `Capabilities.showsRowMenuButtonAlways` answers it. When false it comes
  /// only while the row is hovered or focused.
  final bool alwaysShowsMore;

  final ValueChanged<String> onTap;

  /// Called for Play. Without it there is no Play.
  final ValueChanged<String>? onPlay;

  /// Called for Shuffle. Without it there is no Shuffle.
  final ValueChanged<String>? onShuffle;

  /// Called for a long press, after which no tap is reported, and for the
  /// screen reader's 'More actions'.
  final RowMenuCallback? onLongPress;

  /// Called for a right-click, and for the menu key and Shift+F10.
  final RowMenuCallback? onRightClick;

  /// Called for '...'. Without it there is no '...'.
  final RowMenuCallback? onMore;

  @override
  Widget build(BuildContext context) {
    assert(factLines.length <= 2, 'An artist has at most two fact lines.');
    return RowPress(
      id: id,
      spokenText: spokenCollection(
        kind: .artist,
        name: name,
        facts: [...factLines, ?detail],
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
      builder: (input) => ArtistRowFace(this, input),
    );
  }
}
