import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'card.dart';
import 'collection_words.dart';
import 'cover.dart' show CoverShape;
import 'cover_chip.dart';
import 'cover_tick_box.dart';
import 'item_cover.dart';
import 'row_buttons.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'row_words.dart';

/// Where the parts of a [Card] stand in it.
enum _Places {
  square(cover: 7, words: 5, wordsRight: 5, gap: 12, foot: 5, tick: 6),
  squareOnWide(cover: 8, words: 6, wordsRight: 6, gap: 12, foot: 5, tick: 7),

  // The ring of a round cover stands outside of it.
  round(cover: 13, words: 5, wordsRight: 5, gap: 18, foot: 5, tick: 8),
  roundOnWide(cover: 20, words: 12, wordsRight: 8, gap: 28, foot: 15, tick: 13);

  const _Places({
    required this.cover,
    required this.words,
    required this.wordsRight,
    required this.gap,
    required this.foot,
    required this.tick,
  });

  factory _Places.of(CoverShape shape, {required bool isWide}) =>
      switch (shape) {
        .square => isWide ? squareOnWide : square,
        .round => isWide ? roundOnWide : round,
      };

  /// From the edges of the card to the cover.
  final double cover;

  /// From the left edge of the card to its words.
  final double words;
  final double wordsRight;

  /// Between the cover and the words.
  final double gap;

  /// Below the words.
  final double foot;

  /// From the corner of the card to the tick box.
  final double tick;
}

/// How a [Card] is drawn.
class CardFace extends StatelessWidget {
  const CardFace(this.card, this.input, {super.key});

  final Card card;
  final RowInput input;

  /// Between the actions on the cover and what is below them.
  static const _belowActions = 4.0;

  /// Below this width a cover has no room for two actions beside each other.
  static const _actionsBesideFrom = 94.0;

  /// From the edges of a [Card] with a square cover to that cover.
  static double besideSquareCover({required bool isWide}) =>
      _Places.of(.square, isWide: isWide).cover;

  static const _more = RowMoreLook.framed;

  /// From '...' to the right edge of the card, and from the words to '...'.
  static const _moreRight = 4.0;
  static const _moreGap = 2.0;

  /// Between two lines of words.
  static const _lineGap = 1.0;

  _Places get _places => .of(card.kind.coverShape, isWide: input.isWide);

  bool get _isPicking => card.tickBox != null;

  bool get _hasMore => input.hasMoreWhile(isPicking: _isPicking);

  bool get _showsMore =>
      _hasMore &&
      input.showsMore(always: card.alwaysShowsMore, isPicking: _isPicking);

  bool get _hasActions =>
      input.isWide && !_isPicking && card.actions.isNotEmpty;

  @override
  Widget build(BuildContext context) => RowFrame(
    isPressed: input.isPressed,
    emphasis: input.emphasisOf(card.tickBox),
    groundInsets: EdgeInsets.zero,
    seed: card.title.length,
    minHeight: 0,
    rule: null,
    child: LayoutBuilder(
      builder: (context, room) => _laidOut(context, room.maxWidth),
    ),
  );

  Widget _laidOut(BuildContext context, double width) {
    final edge = _places.cover;
    final widest = math.max(0.0, width - 2 * edge);
    final size = math.min(card.coverSize ?? widest, widest);
    final button = _isPicking ? null : _playOrPause();
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.only(left: edge, top: edge),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox.square(dimension: size, child: _cover()),
              ),
            ),
            _wordsAndMore(context, width),
          ],
        ),
        if (card.tickBox case final look?)
          Positioned(
            left: _places.tick,
            top: _places.tick,
            child: _part(CoverTickBox(look, seed: card.title.length)),
          ),
        if (button != null)
          Positioned(
            left: edge + size - CoverChip.size,
            top: edge + size - CoverChip.size,
            child: button,
          ),
        if (_hasActions)
          _actions(
            coverFoot: edge + size,
            hasPlay: button != null,
            isStacked: button == null && size < _actionsBesideFrom,
          ),
      ],
    );
  }

  /// What is heard can be paused, also where nothing of it can be started.
  CoverChip? _playOrPause() {
    if (card.onPause case final onPause?) {
      return CoverChip(
        sign: .pause,
        label: 'Pause ${card.title}',
        onTap: () => onPause(card.id),
      );
    }
    if (card.onPlay case final onPlay?) {
      return CoverChip(
        sign: .play,
        label: 'Play ${card.title}',
        enabled: card.canPlay,
        onTap: () => onPlay(card.id),
      );
    }
    return null;
  }

  Widget _part(Widget child) =>
      RowPart(canPlay: card.canPlay, tickBox: card.tickBox, child: child);

  Widget _cover() => _part(
    ItemCover(
      shape: card.kind.coverShape,
      isPlaying: card.isPlaying,
      showsLabel: !(_hasActions && input.isActive),
      seed: card.title.length,
      child: card.cover,
    ),
  );

  /// They may be wider than the cover, and stay on the card. On a round cover,
  /// which has little room at its foot, half of them is below its edge.
  Widget _actions({
    required double coverFoot,
    required bool hasPlay,
    required bool isStacked,
  }) {
    final height = isStacked
        ? RowActionButtons.heightStackedOnCover(card.actions.length)
        : RowActionButtons.heightOnCover;
    final isRound = card.kind.coverShape == .round;
    final foot = isRound
        ? coverFoot + height / 2
        : coverFoot - _belowActions - (hasPlay ? CoverChip.size : 0);
    return Positioned(
      left: isRound ? 4 : _places.cover,
      right: 4,
      top: foot - height,
      height: height,
      child: Align(
        alignment: isRound ? Alignment.bottomCenter : Alignment.bottomLeft,
        child: isStacked
            ? RowActionButtons.stackedOnCover(
                card.actions,
                isShown: input.isActive,
              )
            : RowActionButtons.onCover(card.actions, isShown: input.isActive),
      ),
    );
  }

  /// The words keep to the lines they have at rest, so that the card stays as
  /// high as it is when '...' comes.
  Widget _wordsAndMore(BuildContext context, double width) {
    final atRest = width - _places.words - _places.wordsRight;
    final besideMore =
        width - _places.words - _moreGap - _more.target.width - _moreRight;
    final title = TextSpan(
      text: card.title,
      style: context.osml
          .type(.body)
          .copyWith(
            color: context.osml.color(.text),
            fontWeight: FontWeight(card.tickBox == .ticked ? 650 : 520),
          ),
    );
    final lines = typedLines(
      context,
      title,
      maxWidth: math.max(
        0,
        _hasMore && card.alwaysShowsMore ? besideMore : atRest,
      ),
      maxLines: card.titleLines,
    ).count;
    // Level with the words, and clear of the actions on a round cover.
    final moreTop = _places.gap / 2;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: _hasMore ? moreTop + _more.target.height : 0,
      ),
      child: Stack(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              _places.words,
              _places.gap,
              _showsMore
                  ? _moreGap + _more.target.width + _moreRight
                  : _places.wordsRight,
              _places.foot,
            ),
            child: _part(_words(title, lines: lines)),
          ),
          if (_showsMore)
            Positioned(
              right: _moreRight,
              top: moreTop,
              bottom: 0,
              child: Center(
                child: RowMoreButton(look: _more, onTap: input.onMore!),
              ),
            ),
        ],
      ),
    );
  }

  Widget _words(TextSpan title, {required int lines}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: _lineGap,
    children: [
      Text.rich(title, maxLines: lines, overflow: TextOverflow.ellipsis),
      ...factLinesWithState(
        card.factLines,
        card.download.stateOn(isWide: input.isWide),
      ),
    ],
  );
}
