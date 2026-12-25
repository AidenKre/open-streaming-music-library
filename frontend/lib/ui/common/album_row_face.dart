import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'album_row.dart';
import 'collection_words.dart';
import 'item_cover.dart';
import 'row_buttons.dart';
import 'row_lines.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'row_words.dart';

/// How an [AlbumRow] is drawn.
class AlbumRowFace extends StatelessWidget {
  const AlbumRowFace(this.row, this.input, {super.key});

  final AlbumRow row;
  final RowInput input;

  bool get _isPicking => row.tickBox != null;

  bool get _hasMore => input.hasMoreWhile(isPicking: _isPicking);

  @override
  Widget build(BuildContext context) {
    final left = CoverRowMeasures.left(isWide: input.isWide);
    final tickWidth = _isPicking ? RowTickBox.widthAt(context) : 0.0;
    return RowFrame(
      isPressed: input.isPressed,
      emphasis: input.emphasisOf(row.tickBox),
      groundInsets: input.groundInsetsBesideCover,
      seed: row.title.length,
      minHeight: CoverRowMeasures.minHeight,
      rule: row.ruled && input.isWide
          ? (
              left:
                  left +
                  tickWidth +
                  CoverRowMeasures.coverSize +
                  CoverRowMeasures.coverGap,
              right: 6,
              bottom: CoverRowMeasures.ruleBottom,
            )
          : null,
      child: Padding(
        padding: EdgeInsets.only(
          left: left,
          right: CoverRowMeasures.right(
            isWide: input.isWide,
            hasMore: _hasMore,
          ),
        ),
        child: Row(
          children: [
            if (row.tickBox case final look?)
              _part(RowTickBox(look, label: row.title)),
            _part(
              SizedBox.square(
                dimension: CoverRowMeasures.coverSize,
                child: ItemCover(
                  isPlaying: row.isPlaying,
                  seed: row.title.length,
                  child: row.cover,
                ),
              ),
            ),
            const SizedBox(width: CoverRowMeasures.coverGap),
            Expanded(child: _body(context)),
            if (_hasMore)
              RowMoreSlot.besideCover(
                isWide: input.isWide,
                isShown: input.showsMore(
                  always: row.alwaysShowsMore,
                  isPicking: _isPicking,
                ),
                onTap: input.onMore!,
              ),
          ],
        ),
      ),
    );
  }

  Widget _part(Widget child) =>
      RowPart(canPlay: row.canPlay, tickBox: row.tickBox, child: child);

  RowWord? get _state => row.download.stateOn(isWide: input.isWide);

  Widget _body(BuildContext context) => LinesBesideActions(
    lines: _words,
    actions: input.isWide && !_isPicking ? row.actions : const [],
    areActionsShown: input.isActive,
    leastLinesWidth: _leastLines(context),
  );

  /// The room in which the state of the download is whole under the title,
  /// beside the moving bars.
  double _leastLines(BuildContext context) => switch (_state) {
    null => 0,
    final state =>
      typedWidth(
            context,
            RowWords.spanOf(context.osml, [state], step: .detail),
          ).ceilToDouble() +
          (row.isPlaying ? _beside(const []).widthAt(context) : 0),
  };

  BesideLines _beside(List<RowWord> words) =>
      BesideLines(words, hasBars: row.isPlaying);

  /// On a wide layout the detail and the state stand beside the lines where
  /// their part of the [room] is enough for them, and else in the second line,
  /// as on a compact one. The word 'Playing' is left out where it has no room.
  /// The actions count as shown, so that nothing changes its place for them.
  Widget _words(BuildContext context, LinesRoom room) {
    final state = _state;
    final detail = switch (row.detail) {
      null => null,
      final detail => RowWord(detail),
    };
    bool fits(List<RowWord> words) {
      final width = _beside(words).widthAt(context);
      return room.besideActions(
        (open) => width <= BesideLines.largestShare * open,
      );
    }

    final marks = [?detail, ?state];
    final areBeside = input.isWide && fits(marks);
    final beside = [
      if (areBeside) ...marks,
      if (areBeside && row.isPlaying && fits([...marks, RowWord.playing]))
        RowWord.playing,
    ];
    return Row(
      children: [
        Expanded(
          child: _part(
            _lines(
              context,
              facts: [
                for (final fact in row.facts) RowWord(fact),
                if (!areBeside) ?detail,
              ],
              state: areBeside ? null : state,
            ),
          ),
        ),
        if (row.isPlaying || beside.isNotEmpty) _part(_beside(beside)),
      ],
    );
  }

  Widget _lines(
    BuildContext context, {
    required List<RowWord> facts,
    required RowWord? state,
  }) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 2.5,
    children: [
      Text(
        row.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.osml
            .type(.body)
            .copyWith(
              color: context.osml.color(.text),
              fontWeight: FontWeight(
                row.isPlaying || row.tickBox == .ticked ? 650 : 520,
              ),
            ),
      ),
      if (facts.isNotEmpty || state != null)
        FactsAndState(
          facts: facts,
          states: [?state],
          step: .detail,
          ink: row.isPlaying && !input.isWide ? .firstInk : .textMuted,
        ),
    ],
  );
}
