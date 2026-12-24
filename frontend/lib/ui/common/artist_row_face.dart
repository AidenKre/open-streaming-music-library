import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'artist_row.dart';
import 'artist_row_places.dart';
import 'collection_words.dart';
import 'item_cover.dart';
import 'playing_bars.dart';
import 'row_buttons.dart';
import 'row_lines.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'row_words.dart';

/// How an [ArtistRow] is drawn.
class ArtistRowFace extends StatelessWidget {
  const ArtistRowFace(this.row, this.input, {super.key});

  final ArtistRow row;
  final RowInput input;

  static const _pictureSize = 38.0;

  /// Between two lines of words.
  static const _lineGap = 1.5;

  bool get _isPicking => row.tickBox != null;

  bool get _hasMore => input.hasMoreWhile(isPicking: _isPicking);

  bool get _hasActions => input.isWide && !_isPicking && row.actions.isNotEmpty;

  /// From the left edge of the row, or from the tick box, to the ring.
  double get _left => input.isWide ? 11 : 17;

  double get _afterPicture => input.isWide ? 19 : 13;

  double get _right => input.isWide ? 6 : 16;

  /// The ring of a round button stands 5 pixels inside its target.
  double get _rightOfButtons => _right - 5;

  List<Widget> get _playButtons => [
    if (!_isPicking) ...[
      if (row.onPlay case final onPlay?) _playButton('Play', .play, onPlay),
      if (row.onShuffle case final onShuffle?)
        _playButton('Shuffle', .shuffle, onShuffle),
    ],
  ];

  Widget _playButton(String verb, OsmlSign sign, ValueChanged<String> report) =>
      SizedBox.square(
        dimension: ArtistRowPlaces.buttonSize,
        // With more its ring would not stay on the button.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.15,
          child: RoundButton(
            sign: sign,
            label: '$verb ${row.name}',
            enabled: row.canPlay,
            onTap: () => report(row.id),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => RowFrame(
    isPressed: input.isPressed,
    emphasis: input.emphasisOf(row.tickBox),
    groundInsets: input.groundInsetsBesideCover,
    seed: row.name.length,
    minHeight: 0,
    rule: row.ruled
        ? (left: input.isWide ? 8 : 16, right: input.isWide ? 6 : 16, bottom: 0)
        : null,
    child: LayoutBuilder(
      builder: (context, room) => _laidOut(context, room.maxWidth),
    ),
  );

  Widget _laidOut(BuildContext context, double width) {
    final tickWidth = _isPicking ? RowTickBox.widthAt(context) : 0.0;
    final textsLeft = _left + tickWidth + _pictureSize + _afterPicture;
    final textsWidth = width - textsLeft - _right;
    final nameWidth = textsWidth - (_hasMore ? ArtistRowPlaces.moreWidth : 0);
    final name = typedLines(
      context,
      _nameSpan(context),
      maxWidth: nameWidth,
      maxLines: 2,
    );
    final buttons = _playButtons;
    final facts = _factLines(context);
    final places = ArtistRowPlaces(
      nameHeight: name.height,
      factsHeight: _factsHeight(context, facts.length),
      isWide: input.isWide,
      isRuled: row.ruled,
      hasMore: _hasMore,
      hasButtons: buttons.isNotEmpty,
      hasActions: _hasActions,
    );

    return SizedBox(
      height: places.height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: _isPicking ? _left - 1 : _left,
            top: places.picture,
            child: _part(_lead()),
          ),
          Positioned(
            left: textsLeft,
            top: places.name + name.height + _lineGap,
            height: math.max(0, places.factsHeight - _lineGap),
            width: buttons.isEmpty
                ? nameWidth
                : width -
                      textsLeft -
                      _rightOfButtons -
                      buttons.length * ArtistRowPlaces.buttonSize -
                      4,
            child: _part(_facts(facts)),
          ),
          Positioned(
            left: textsLeft,
            top: places.nameLine,
            width: nameWidth,
            child: _nameLine(context, places, nameWidth, lines: name.count),
          ),
          if (buttons.isNotEmpty)
            Positioned(
              right: _rightOfButtons,
              top: places.buttons,
              child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
            ),
          if (_hasMore) _more(places),
        ],
      ),
    );
  }

  Widget _part(Widget child) =>
      RowPart(canPlay: row.canPlay, tickBox: row.tickBox, child: child);

  Widget _lead() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (row.tickBox case final look?) RowTickBox(look, label: row.name),
      if (_isPicking) const SizedBox(width: 1),
      SizedBox.square(
        dimension: _pictureSize,
        child: ItemCover(
          shape: .round,
          isPlaying: row.isPlaying,
          seed: row.name.length,
          child: row.cover,
        ),
      ),
    ],
  );

  TextSpan _nameSpan(BuildContext context) => TextSpan(
    text: row.name,
    style: context.osml
        .type(.body)
        .copyWith(
          color: context.osml.color(.text),
          fontWeight: FontWeight(
            row.isPlaying || row.tickBox == .ticked ? 650 : 560,
          ),
        ),
  );

  /// The name, and the actions while they are shown. It keeps to the [lines] it
  /// has without them, so that the row stays as high as it is.
  Widget _nameLine(
    BuildContext context,
    ArtistRowPlaces places,
    double width, {
    required int lines,
  }) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Padding(
          padding: EdgeInsets.only(top: places.name - places.nameLine),
          child: _part(
            Text.rich(
              _nameSpan(context),
              maxLines: lines,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
      if (_hasActions)
        Padding(
          padding: EdgeInsets.only(top: places.actions - places.nameLine),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: LinesBesideActions.actionsShare * width,
            ),
            child: RowActionButtons(
              row.actions,
              isShown: input.isActive,
              isSmall: true,
            ),
          ),
        ),
    ],
  );

  /// How high so many [lines] and the moving bars beside them are, with the gap
  /// under the name.
  double _factsHeight(BuildContext context, int lines) {
    final line = typedLines(
      context,
      RowWords.spanOf(context.osml, const [RowWord('0')], step: .detail),
      maxWidth: double.infinity,
      maxLines: 1,
    ).height;
    return math.max(
      lines * (_lineGap + line),
      row.isPlaying ? _lineGap + PlayingBars.heightAt(context) : 0,
    );
  }

  /// The lines under the name, the last one with the state of the download.
  List<Widget> _factLines(BuildContext context) {
    final state = row.download.stateOn(isWide: input.isWide);
    final lines = [
      for (final line in row.factLines) [RowWord(line)],
      if (row.factLines.isEmpty && state != null) const <RowWord>[],
    ];
    return [
      for (final (index, line) in lines.indexed)
        FactsAndState(
          facts: line,
          state: index == lines.length - 1 ? state : null,
          step: .detail,
          ink: row.isPlaying && !input.isWide ? .firstInk : .textMuted,
        ),
    ];
  }

  /// [lines] with the moving bars at their right end while the artist plays.
  /// The bars may be higher than the lines, which stay at the top.
  Widget _facts(List<Widget> lines) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: _lineGap,
          children: lines,
        ),
      ),
      if (row.isPlaying) ...[const SizedBox(width: 4), const PlayingBars()],
    ],
  );

  Widget _more(ArtistRowPlaces places) => Positioned(
    right: _right,
    top: places.more,
    child: RowMoreSlot(
      look: .framed,
      gap: ArtistRowPlaces.moreGap,
      isShown: input.showsMore(
        always: row.alwaysShowsMore,
        isPicking: _isPicking,
      ),
      onTap: input.onMore!,
    ),
  );
}
