import 'package:flutter/widgets.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/row_buttons.dart';
import 'package:frontend/ui/common/row_parts.dart';
import 'package:frontend/ui/common/row_press.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// A single in a frame, 68 pixels high: its cover, and beside that its title
/// and another artist, its year and its length, where these are known.
///
/// While a pointer or the keyboard focus is on it, on a layout that is not
/// compact, its [actions] stand in the place of the year, and '...' at the
/// right. It has no play button: a press plays it.
class SingleCard extends StatelessWidget {
  const SingleCard(
    this.single, {
    super.key,
    this.otherArtist,
    required this.actions,
    required this.alwaysShowsMore,
    required this.onTap,
    required this.onLongPress,
    required this.onRightClick,
    required this.onMore,
  });

  final LibraryTrackRow single;

  /// Stands before the year. Null where the single is by the artist of the
  /// page.
  final String? otherArtist;
  final List<RowAction> actions;

  /// Whether '...' does not wait for a pointer.
  final bool alwaysShowsMore;
  final ValueChanged<String> onTap;
  final RowMenuCallback onLongPress;
  final RowMenuCallback onRightClick;

  /// Null for a card without '...'.
  final RowMenuCallback? onMore;

  static const _cover = 56.0;
  static const _height = 68.0;
  static const _aroundCover = 6.0;
  static const _afterCover = 14.0;
  static const _atEnd = 10.0;
  static const _aboveWords = 14.0;
  static const _betweenLines = 3.0;

  @override
  Widget build(BuildContext context) => RowPress(
    id: single.id,
    spokenText: [
      single.title,
      for (final fact in _facts) fact.text,
      if (!single.canPlay) spokenCannotPlay,
    ].join(', '),
    tickBox: null,
    takesTap: single.canPlay,
    actions: actions,
    onTap: onTap,
    onLongPress: onLongPress,
    onRightClick: onRightClick,
    onMore: onMore,
    builder: (input) => Box(
      color: .border,
      seed: single.title.length,
      child: RowFrame(
        isPressed: input.isPressed,
        emphasis: input.emphasisOf(null),
        groundInsets: EdgeInsets.zero,
        seed: single.title.length,
        minHeight: _height,
        rule: null,
        child: _content(context, input),
      ),
    ),
  );

  List<RowWord> get _facts => [
    if (otherArtist case final name?) RowWord(name),
    if (single.year case final year?) RowWord('$year'),
    if (single.length case final length?)
      RowWord(
        formatTrackDuration(
          length.inMilliseconds / Duration.millisecondsPerSecond,
        ),
      ),
    if (single.isPlaying) RowWord.playing,
  ];

  Widget _content(BuildContext context, RowInput input) => Row(
    crossAxisAlignment: .start,
    children: [
      const SizedBox(width: _aroundCover),
      Padding(
        padding: const EdgeInsets.only(top: _aroundCover),
        child: _part(
          SizedBox.square(
            dimension: _cover,
            child: ItemCover(
              tapeInk: null,
              seed: single.title.length,
              child: Cover(single.coverArtId, seed: single.title.length),
            ),
          ),
        ),
      ),
      const SizedBox(width: _afterCover),
      Expanded(child: _words(context, input)),
      if (onMore != null &&
          input.showsMore(always: alwaysShowsMore, isPicking: false))
        SizedBox(
          height: _height,
          child: Center(
            child: RowMoreButton(look: .framed, onTap: input.onMore!),
          ),
        )
      else
        const SizedBox(width: _atEnd),
    ],
  );

  Widget _part(Widget child) =>
      RowPart(canPlay: single.canPlay, tickBox: null, child: child);

  /// The actions lie over the second line, so that the title stays.
  Widget _words(BuildContext context, RowInput input) {
    final hasActions = input.isWide && input.isActive && actions.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: _aboveWords),
      child: Column(
        mainAxisSize: .min,
        crossAxisAlignment: .stretch,
        spacing: _betweenLines,
        children: [
          _part(
            Text(
              single.title,
              maxLines: 1,
              overflow: .ellipsis,
              style: context.osml
                  .type(.body)
                  .copyWith(
                    color: context.osml.color(.text),
                    fontWeight: const FontWeight(520),
                  ),
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: input.isWide ? RowActionButtons.heightOnCover : 0,
            ),
            child: hasActions
                ? Align(
                    alignment: .topLeft,
                    heightFactor: 1,
                    child: RowActionButtons.onCover(actions, isShown: true),
                  )
                : _part(RowWords(_facts, step: .detail)),
          ),
        ],
      ),
    );
  }
}
