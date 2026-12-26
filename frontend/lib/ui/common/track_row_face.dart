import 'package:flutter/widgets.dart';

import 'row_buttons.dart';
import 'row_ground.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'track_row.dart';
import 'track_row_on_one_line.dart';
import 'track_row_on_two_lines.dart';
import 'track_row_parts.dart';
import 'track_row_words.dart';

/// How a [TrackRow] is drawn.
class TrackRowFace extends StatelessWidget {
  const TrackRowFace(this.row, this.input, {super.key});

  final TrackRow row;
  final RowInput input;

  bool get _isWide => input.isWide;

  bool get _isPicking => row.tickBox != null;

  bool get _hasCover => row.cover != null;

  bool get _hasMore => input.hasMoreWhile(isPicking: _isPicking);

  int get _seed => row.number ?? row.title.length;

  TrackRowLead get _lead => TrackRowLead(row, isWide: _isWide);

  RowEmphasis get _emphasis {
    // Among covers the bars alone tell which one is playing.
    final isPlayingLine = row.isPlaying && !_hasCover && !_isPicking;
    return isPlayingLine ? .full : input.emphasisOf(row.tickBox);
  }

  EdgeInsets get _groundInsets {
    if (_hasCover) return input.groundInsetsBesideCover;
    return _isWide
        ? const EdgeInsets.fromLTRB(0, 1, 0, 2)
        : const EdgeInsets.symmetric(horizontal: 8, vertical: 2);
  }

  double get _left {
    final isInLine = _isWide || _isPicking || (_hasCover && !row.isInQueue);
    return isInLine ? CoverRowMeasures.left(isWide: _isWide) : 18;
  }

  double get _right {
    // The target of the x reaches past the end of what else the page has.
    if (row.onRemove != null) return _isWide ? 0 : 2;
    if (_isWide && _hasMore && !_hasCover) return 10;
    final right = CoverRowMeasures.right(isWide: _isWide, hasMore: _hasMore);
    // A compact row with a number ends 4 pixels nearer to the edge.
    return _isWide || row.number == null ? right : right - 4;
  }

  @override
  Widget build(BuildContext context) => RowFrame(
    isPressed: input.isPressed,
    emphasis: _emphasis,
    groundInsets: _groundInsets,
    seed: _seed,
    minHeight: _hasCover ? CoverRowMeasures.minHeight : 48,
    // It runs from the title on.
    rule: row.ruled && _isWide
        ? (
            left: _left + _lead.widthAt(context),
            right: 6,
            bottom: _hasCover ? CoverRowMeasures.ruleBottom : -5,
          )
        : null,
    child: Padding(
      padding: EdgeInsets.only(left: _left, right: _right),
      child: Row(
        children: [
          _lead,
          Expanded(child: _body()),
          if (_hasMore) _more(),
          if (row.onRemove case final onRemove?)
            RowRemoveButton(title: row.title, onTap: () => onRemove(row.id)),
        ],
      ),
    ),
  );

  Widget _body() => _isWide && !_hasCover
      ? TrackRowOnOneLine(row, isActive: input.isActive)
      : TrackRowOnTwoLines(row, isWide: _isWide, isActive: input.isActive);

  Widget _more() {
    final isShown = input.showsMore(
      always: row.alwaysShowsMore,
      isPicking: _isPicking,
    );
    final onTap = input.onMore!;
    if (_hasCover || !_isWide) {
      return RowMoreSlot.besideCover(
        isWide: _isWide,
        isShown: isShown,
        onTap: onTap,
      );
    }
    return RowMoreSlot(look: .bare, gap: 10, isShown: isShown, onTap: onTap);
  }
}
