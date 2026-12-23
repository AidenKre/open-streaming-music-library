import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'album_row.dart';
import 'collection_words.dart';
import 'item_cover.dart';
import 'playing_bars.dart';
import 'row_buttons.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'row_words.dart';

/// How an [AlbumRow] is drawn.
class AlbumRowFace extends StatelessWidget {
  const AlbumRowFace(this.row, this.input, {super.key});

  final AlbumRow row;
  final RowInput input;

  static const _coverSize = 40.0;
  static const _coverGap = 12.0;

  bool get _isPicking => row.tickBox != null;

  /// A compact row gives up the room of '...' while albums are picked.
  bool get _hasMore => input.onMore != null && (input.isWide || !_isPicking);

  double get _left => input.isWide ? 8 : 16;

  double get _right {
    if (input.isWide) return 6;
    // The frame of '...' stands 2 pixels inside its target.
    return _hasMore ? 16 : 18;
  }

  @override
  Widget build(BuildContext context) {
    final tickWidth = _isPicking ? RowTickBox.widthAt(context) : 0.0;
    return RowFrame(
      isPressed: input.isPressed,
      emphasis: input.emphasisOf(row.tickBox),
      groundInsets: input.isWide
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 6),
      seed: row.title.length,
      minHeight: 52,
      // It lies on the next row.
      rule: row.ruled
          ? (
              left: _left + tickWidth + _coverSize + _coverGap,
              right: input.isWide ? 6 : 16,
              bottom: -8,
            )
          : null,
      child: Padding(
        padding: EdgeInsets.only(left: _left, right: _right),
        child: Row(
          children: [
            if (row.tickBox case final look?)
              _part(RowTickBox(look, label: row.title)),
            _part(
              SizedBox.square(
                dimension: _coverSize,
                child: ItemCover(
                  isPlaying: row.isPlaying,
                  seed: row.title.length,
                  child: row.cover,
                ),
              ),
            ),
            const SizedBox(width: _coverGap),
            Expanded(child: _body()),
            if (_hasMore)
              RowMoreSlot(
                look: input.isWide ? .framedWide : .framed,
                gap: input.isWide ? 8 : 4,
                isShown: !_isPicking && (row.alwaysShowsMore || input.isActive),
                onTap: input.onMore!,
              ),
          ],
        ),
      ),
    );
  }

  Widget _part(Widget child) => RowPart(
    isDimmed: !row.canPlay || row.tickBox == .unpickable,
    child: child,
  );

  RowWord? get _state => row.download.stateOn(isWide: input.isWide);

  /// The lines, what stands beside them, and the actions.
  Widget _body() => LayoutBuilder(
    builder: (context, room) => Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, open) => _words(context, open.maxWidth),
          ),
        ),
        if (input.isWide && !_isPicking && row.actions.isNotEmpty)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(
                0.65 * room.maxWidth,
                math.max(0, room.maxWidth - _leastLines(context)),
              ),
            ),
            child: RowActionButtons(
              row.actions,
              isShown: input.isActive,
              isSmall: false,
            ),
          ),
      ],
    ),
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
          (row.isPlaying ? _besideWidth(context, const []) : 0),
  };

  static const _gap = 12.0;
  static const _playing = RowWord(
    'Playing',
    ink: .firstInk,
    weight: FontWeight(650),
  );

  /// On a wide layout the detail and the state stand beside the lines where 60%
  /// of [width] are enough for them, and else in the second line, as on a
  /// compact one. The word 'Playing' is left out where it has no room.
  Widget _words(BuildContext context, double width) {
    final state = _state;
    final detail = switch (row.detail) {
      null => null,
      final detail => RowWord(detail),
    };
    bool fits(List<RowWord> words) =>
        _besideWidth(context, words) <= 0.6 * width;

    final marks = [?detail, ?state];
    final areBeside = input.isWide && fits(marks);
    final beside = [
      if (areBeside) ...marks,
      if (areBeside && row.isPlaying && fits([...marks, _playing])) _playing,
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
        if (row.isPlaying) ...[
          const SizedBox(width: _gap),
          _part(const PlayingBars()),
          SizedBox(width: _afterBars(beside)),
        ],
        if (beside.isNotEmpty) ...[
          if (!row.isPlaying) const SizedBox(width: _gap),
          _part(RowWords(beside)),
        ],
      ],
    );
  }

  double _afterBars(List<RowWord> words) => words.isEmpty ? 3 : 11;

  double _besideWidth(BuildContext context, List<RowWord> words) =>
      _gap +
      (row.isPlaying ? PlayingBars.widthAt(context) + _afterBars(words) : 0) +
      typedWidth(context, RowWords.spanOf(context.osml, words)).ceil();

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
          state: state,
          step: .detail,
          ink: row.isPlaying && !input.isWide ? .firstInk : .textMuted,
        ),
    ],
  );
}
