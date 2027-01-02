import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/collection_words.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/row_buttons.dart';
import 'package:frontend/ui/common/row_parts.dart';
import 'package:frontend/ui/common/row_press.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// An artist in a short section: a small round picture with the name and the
/// [plays] centred below it, each on one line.
///
/// While a pointer or the keyboard focus is on it, on a layout that is not
/// compact, its [actions] lie on the picture, and '...' stands beside the
/// words, which give way to it.
class PlayedArtistTile extends StatelessWidget {
  const PlayedArtistTile(
    this.artist, {
    super.key,
    required this.plays,
    required this.actions,
    required this.onTap,
    required this.onLongPress,
    required this.onRightClick,
    required this.onMore,
  });

  final LibraryArtistRow artist;

  /// '9 plays'. Null where that is not known.
  final String? plays;
  final List<RowAction> actions;
  final ValueChanged<String> onTap;
  final RowMenuCallback onLongPress;
  final RowMenuCallback onRightClick;
  final RowMenuCallback onMore;

  /// The ring of the picture stands outside of it.
  static const _abovePicture = 6.0;
  static const _picture = 56.0;
  static const _abovePlays = 2.0;
  static const _aboveName = 10.0;

  /// At either side of the words.
  static const _besideWords = 3.0;
  static const _besideWordsOnWide = 6.0;

  @override
  Widget build(BuildContext context) => RowPress(
    id: artist.id,
    spokenText: spokenCollection(
      kind: .artist,
      name: artist.name,
      facts: [?plays],
      isPlaying: artist.isPlaying,
      download: artist.download ?? const CollectionNotDownloaded(),
      canPlay: artist.canPlay,
    ),
    tickBox: null,
    takesTap: true,
    actions: actions,
    onTap: onTap,
    onLongPress: onLongPress,
    onRightClick: onRightClick,
    onMore: onMore,
    builder: (input) => RowFrame(
      isPressed: input.isPressed,
      emphasis: input.emphasisOf(null),
      groundInsets: EdgeInsets.zero,
      seed: artist.name.length,
      minHeight: 0,
      rule: null,
      child: _content(context, input),
    ),
  );

  Widget _content(BuildContext context, RowInput input) {
    final showsMore = input.showsMore(always: false, isPicking: false);
    final beside = input.isWide ? _besideWordsOnWide : _besideWords;
    return Stack(
      children: [
        Column(
          crossAxisAlignment: .stretch,
          children: [
            const SizedBox(height: _abovePicture),
            Center(child: _part(_pictureInRing)),
            const SizedBox(height: _aboveName),
            Padding(
              padding: EdgeInsets.only(
                left: showsMore ? 0 : beside,
                right: showsMore ? RowMoreLook.framed.target.width : beside,
              ),
              child: _part(_words(context)),
            ),
          ],
        ),
        if (input.isWide && actions.isNotEmpty)
          Positioned(
            left: 0,
            top: _abovePicture,
            right: 0,
            child: Center(
              child: RowActionButtons.stackedOnCover(
                actions,
                isShown: input.isActive,
              ),
            ),
          ),
        if (showsMore)
          Positioned(
            right: 0,
            bottom: 0,
            child: RowMoreButton(look: .framed, onTap: input.onMore!),
          ),
      ],
    );
  }

  Widget _part(Widget child) =>
      RowPart(canPlay: artist.canPlay, tickBox: null, child: child);

  Widget get _pictureInRing => SizedBox.square(
    dimension: _picture,
    child: ItemCover(
      shape: .round,
      isPlaying: artist.isPlaying,
      seed: artist.name.length,
      child: Cover(artist.coverArtId, shape: .round, seed: artist.name.length),
    ),
  );

  Widget _words(BuildContext context) {
    final osml = context.osml;
    Text line(String text, OsmlColor ink, {FontWeight? weight}) => Text(
      text,
      maxLines: 1,
      overflow: .ellipsis,
      textAlign: .center,
      style: osml
          .type(.detail)
          .copyWith(color: osml.color(ink), fontWeight: weight),
    );
    return Column(
      crossAxisAlignment: .stretch,
      spacing: _abovePlays,
      children: [
        line(artist.name, .text, weight: const FontWeight(520)),
        if (plays case final plays?) line(plays, .textMuted),
      ],
    );
  }
}
