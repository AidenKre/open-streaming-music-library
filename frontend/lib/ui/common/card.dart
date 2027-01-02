import 'package:flutter/widgets.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/design/tick_box.dart';

import 'card_face.dart';
import 'collection_words.dart';
import 'row_action.dart';
import 'row_press.dart';

/// One track, album or artist of a grid or a shelf: its cover, and under that
/// its title and what else is known. What is not given is left out.
///
/// It is as wide as the room it is given and as high as it needs. The [title]
/// goes on in a second line, where it may, and is cut with '…' after the last.
///
/// On a layout that is not compact it has its [actions] while it is hovered or
/// the keyboard focus is in it: side by side along the lower edge of the cover,
/// where the label 'Playing' gives way to them, or just above Play or Pause. On
/// a small cover without Play they stand below each other.
/// '...' stands under the cover, at the right of what the card says, which
/// gives way to it. Nothing else moves when they come. With a [tickBox] there
/// is no button. A press on a button is not a tap on the card.
///
/// A screen reader finds the card as one item, 'Album, White Room, Mira Velde',
/// with the action 'More actions' where there is an [onLongPress], and each
/// button as an item of its own: 'Play White Room'.
class Card extends StatelessWidget {
  const Card({
    super.key,
    required this.id,
    required this.kind,
    required this.cover,
    this.coverSize,
    required this.title,
    this.titleLines = 2,
    this.factLines = const [],
    this.isPlaying = false,
    this.download = const CollectionNotDownloaded(),
    this.canPlay = true,
    this.tickBox,
    this.actions = const [],
    this.alwaysShowsMore = true,
    required this.onTap,
    this.onPlay,
    this.onPause,
    this.onLongPress,
    this.onRightClick,
    this.onMore,
  }) : assert(
         (onPlay == null && onPause == null) || kind == ItemKind.album,
         'Only an album has a button on its cover that plays or pauses it.',
       );

  /// What the callbacks are given. Never shown.
  final String id;

  final ItemKind kind;

  /// The picture, already cut to the shape of its [kind], in a box that the
  /// card sizes and holds on the page as an `ItemCover`. It is not spoken.
  final Widget cover;

  /// How wide and high the cover is, for one that is narrower than the card and
  /// stands at its left; null for one as wide as the card.
  final double? coverSize;

  /// As a person reads it: an album without a title has its stand-in here.
  final String title;

  /// How many lines the [title] has at most.
  final int titleLines;

  /// At most two lines, each as it is typed: 'Mira Velde', '5 albums · 7
  /// singles'. One that is too long is cut.
  final List<String> factLines;

  /// Whether the current track is this one, or one of it. What holds the cover
  /// is then in the first ink, and a square cover has the label 'Playing'.
  final bool isPlaying;

  /// Shown after the last of the [factLines] as 'Downloaded', on a compact
  /// layout 'Saved', or as '3/12'. While the counts are not known, as for a
  /// single track, that is 'Downloading'. It is never cut: the facts give way.
  final CollectionDownload download;

  /// Whether it, or anything of it, can play now. A card where nothing can is
  /// dimmed and its Play is off, and it still opens. The [actions] say for
  /// themselves whether they are off.
  final bool canPlay;

  /// The box at the top left corner of the cover while the user picks; null at
  /// other times. A press on it is a tap on the card. A ticked card lies on the
  /// colour of what is selected; one that cannot be picked is dimmed and
  /// reports no tap.
  final TickBoxLook? tickBox;

  final List<RowAction> actions;

  /// Whether '...' always stands there, as
  /// `Capabilities.showsRowMenuButtonAlways` answers it. When false it comes
  /// only while the card is hovered or focused.
  final bool alwaysShowsMore;

  final ValueChanged<String> onTap;

  /// Called for Play, a small square button in the lower right corner of the
  /// cover of an album that is always shown. Without it there is none.
  final ValueChanged<String>? onPlay;

  /// Called for Pause, which stands in the place of Play while the album is
  /// heard. Null at other times.
  final ValueChanged<String>? onPause;

  /// Called for a long press, after which no tap is reported, and for the
  /// screen reader's 'More actions'.
  final RowMenuCallback? onLongPress;

  /// Called for a right-click, and for the menu key and Shift+F10.
  final RowMenuCallback? onRightClick;

  /// Called for '...'. Without it there is no '...'.
  final RowMenuCallback? onMore;

  @override
  Widget build(BuildContext context) {
    assert(factLines.length <= 2, 'A card has at most two fact lines.');
    return RowPress(
      id: id,
      spokenText: spokenCollection(
        kind: kind,
        name: title,
        facts: factLines,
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
      builder: (input) => CardFace(this, input),
    );
  }
}
