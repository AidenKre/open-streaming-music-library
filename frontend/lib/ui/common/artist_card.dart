import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/collection_download.dart';

import 'artist_card_face.dart';
import 'collection_words.dart';
import 'row_action.dart';
import 'row_press.dart';

/// One artist of a wide grid, in a frame: the picture, beside it the name and
/// what else is known, under them Play and Shuffle with their words, and at the
/// foot a strip of small album covers. What is not given is left out. While the
/// user picks artists, an artist `Card` stands in its place.
///
/// It is as wide as the room it is given, about 380 pixels, and as high as it
/// needs. The [name] goes on in a second line and is cut with '…' after that.
///
/// On a layout that is not compact it has its [actions] while it is hovered or
/// the keyboard focus is in it. They stand at the right end of the foot, and
/// '...' after them. The strip then has as many covers as fit beside them, at
/// most four, and nothing else moves. A press on a button is not a tap on the
/// card.
///
/// A screen reader finds the card as one item, 'Artist, Mira Velde, 5 albums',
/// with the action 'More actions' where there is an [onLongPress], and each
/// button as an item of its own: 'Play Mira Velde', 'Shuffle Mira Velde'.
class ArtistCard extends StatelessWidget {
  const ArtistCard({
    super.key,
    required this.id,
    required this.cover,
    required this.name,
    this.factLines = const [],
    this.albumCovers = const [],
    this.albumCount,
    this.isPlaying = false,
    this.download = const CollectionNotDownloaded(),
    this.canPlay = true,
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

  /// The picture, already round, in a box that the card sizes and rings with
  /// dots. It is not spoken.
  final Widget cover;

  final String name;

  /// At most two lines, each as it is typed: '5 albums · 56 tracks'. One that
  /// is too long is cut.
  final List<String> factLines;

  /// The covers of their albums, each in a small square that the card sizes.
  /// The first six are shown, or as many as fit beside '...', without tape or
  /// marks, and none is spoken. Without any there is no strip.
  final List<Widget> albumCovers;

  /// How many albums there are, where that is more than the [albumCovers] that
  /// are given. How many of them the strip does not show stands after it: '+3'.
  final int? albumCount;

  /// Whether the current track is one of theirs. The ring round the picture is
  /// then in the first ink.
  final bool isPlaying;

  /// Shown after the last of the [factLines] as 'Downloaded' or as '3/12'. While
  /// the counts are not known, that is 'Downloading'. It is never cut: the
  /// facts give way.
  final CollectionDownload download;

  /// Whether anything of theirs can play now. A card where nothing can is
  /// dimmed and its play buttons are off, and it still opens. The [actions] say
  /// for themselves whether they are off.
  final bool canPlay;

  final List<RowAction> actions;

  /// Whether '...' always stands there, as
  /// `Capabilities.showsRowMenuButtonAlways` answers it. When false it comes
  /// only while the card is hovered or focused.
  final bool alwaysShowsMore;

  final ValueChanged<String> onTap;

  /// Called for Play, which is always shown. Without it there is no Play.
  final ValueChanged<String>? onPlay;

  /// Called for Shuffle, which is always shown. Without it there is no Shuffle.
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
        kind: 'Artist',
        name: name,
        facts: factLines,
        isPlaying: isPlaying,
        download: download,
        canPlay: canPlay,
      ),
      tickBox: null,
      takesTap: true,
      actions: actions,
      onTap: onTap,
      onLongPress: onLongPress,
      onRightClick: onRightClick,
      onMore: onMore,
      builder: (input) => ArtistCardFace(this, input),
    );
  }
}
