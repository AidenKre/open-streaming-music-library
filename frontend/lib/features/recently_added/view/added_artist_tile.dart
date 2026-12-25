import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/collection_words.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/row_buttons.dart';
import 'package:frontend/ui/common/row_parts.dart';
import 'package:frontend/ui/common/row_press.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// An artist of All: the round [picture], the name and [when] they came. A
/// press opens the artist.
///
/// On a wide page the words stand beside the picture, with '...' at their
/// right. While a pointer or the keyboard focus is on the tile, its [actions]
/// stand below them. On any other page the words stand below the picture, in
/// the middle, without a button.
class AddedArtistTile extends StatelessWidget {
  const AddedArtistTile(
    this.artist, {
    super.key,
    required this.picture,
    required this.when,
    required this.isWide,
    required this.actions,
    required this.alwaysShowsMore,
    required this.onTap,
    required this.onLongPress,
    required this.onRightClick,
    required this.onMore,
  });

  final LibraryArtistRow artist;

  /// Already round, in a box that the tile sizes.
  final Widget picture;
  final String when;
  final bool isWide;
  final List<RowAction> actions;

  /// Whether '...' does not wait for a pointer or the keyboard focus:
  /// `Capabilities.showsRowMenuButtonAlways` answers it.
  final bool alwaysShowsMore;
  final ValueChanged<String> onTap;
  final RowMenuCallback onLongPress;
  final RowMenuCallback onRightClick;
  final RowMenuCallback onMore;

  static const _pictureSize = 56.0;
  static const _abovePicture = 4.0;
  static const _belowPicture = 10.0;
  static const _aboveWhen = 3.0;
  static const _height = 110.0;

  static const _pictureSizeOnWide = 60.0;
  static const _pictureLeftOnWide = 8.0;
  static const _pictureTopOnWide = 8.0;
  static const _afterPictureOnWide = 6.0;
  static const _aboveWordsOnWide = 16.0;

  /// The words begin so far right of the buttons below them.
  static const _wordsLeft = 4.0;
  static const _wordsTop = 4.0;
  static const _aboveWhenOnWide = 2.0;
  static const _heightOnWide = 90.0;
  static const _besideGroundOnWide = 4.0;
  static const _groundOnWide = EdgeInsets.only(right: _besideGroundOnWide);

  @override
  Widget build(BuildContext context) => RowPress(
    id: artist.id,
    spokenText: spokenCollection(
      kind: .artist,
      name: artist.name,
      facts: [when],
      isPlaying: artist.isPlaying,
      download: const CollectionNotDownloaded(),
      canPlay: artist.canPlay,
    ),
    tickBox: null,
    takesTap: true,
    actions: isWide ? actions : const [],
    onTap: onTap,
    onLongPress: onLongPress,
    onRightClick: onRightClick,
    onMore: isWide ? onMore : null,
    builder: (input) => RowFrame(
      isPressed: input.isPressed,
      emphasis: input.emphasisOf(null),
      groundInsets: isWide ? _groundOnWide : EdgeInsets.zero,
      seed: artist.name.length,
      minHeight: isWide ? _heightOnWide : _height,
      rule: null,
      child: isWide ? _besidePicture(context, input) : _belowIt(context),
    ),
  );

  Widget _part(Widget child) =>
      RowPart(canPlay: artist.canPlay, tickBox: null, child: child);

  Widget _picture(double size) => _part(
    SizedBox.square(
      dimension: size,
      child: ItemCover(
        shape: .round,
        isPlaying: artist.isPlaying,
        seed: artist.name.length,
        child: picture,
      ),
    ),
  );

  Widget _name(BuildContext context) => Text(
    artist.name,
    maxLines: isWide ? 1 : 2,
    textAlign: isWide ? .start : .center,
    overflow: .ellipsis,
    style: context.osml
        .type(isWide ? .body : .detail)
        .copyWith(
          color: context.osml.color(.text),
          fontWeight: FontWeight(isWide ? 600 : 520),
        ),
  );

  Widget _when(BuildContext context) => Text(
    when,
    maxLines: 1,
    overflow: .ellipsis,
    style: context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted)),
  );

  Widget _belowIt(BuildContext context) => Column(
    children: [
      const SizedBox(height: _abovePicture),
      _picture(_pictureSize),
      const SizedBox(height: _belowPicture),
      _part(_name(context)),
      const SizedBox(height: _aboveWhen),
      _part(_when(context)),
    ],
  );

  Widget _besidePicture(BuildContext context, RowInput input) => Row(
    crossAxisAlignment: .start,
    children: [
      Padding(
        padding: const EdgeInsets.only(
          left: _pictureLeftOnWide,
          top: _pictureTopOnWide,
          right: _afterPictureOnWide,
        ),
        child: _picture(_pictureSizeOnWide),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: .start,
          children: [
            const SizedBox(height: _aboveWordsOnWide),
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: RowMoreLook.framed.target.height,
              ),
              child: _words(context, input),
            ),
            SizedBox(
              height: RowActionButtons.smallHeight,
              child: input.isActive && actions.isNotEmpty
                  ? RowActionButtons(
                      actions,
                      isShown: true,
                      isSmall: true,
                      gapBefore: 0,
                    )
                  : null,
            ),
          ],
        ),
      ),
    ],
  );

  Widget _words(BuildContext context, RowInput input) => Row(
    children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(left: _wordsLeft, top: _wordsTop),
          child: _part(
            Column(
              crossAxisAlignment: .start,
              spacing: _aboveWhenOnWide,
              children: [_name(context), _when(context)],
            ),
          ),
        ),
      ),
      if (input.showsMore(always: alwaysShowsMore, isPicking: false))
        Padding(
          padding: _groundOnWide,
          child: RowMoreButton(look: .framed, onTap: input.onMore!),
        ),
    ],
  );
}
