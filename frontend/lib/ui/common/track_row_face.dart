import 'package:flutter/widgets.dart';

import 'row_buttons.dart';
import 'row_ground.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'track_row.dart';
import 'track_row_on_one_line.dart';
import 'track_row_on_two_lines.dart';
import 'track_row_parts.dart';
import 'track_row_with_facts_beside.dart';
import 'track_row_words.dart';

/// How a [TrackRow] is drawn.
class TrackRowFace extends StatelessWidget {
  const TrackRowFace(this.row, this.input, {super.key});

  final TrackRow row;
  final RowInput input;

  bool get _isWide => input.isWide;

  bool get _isPicking => row.tickBox != null;

  bool get _hasCover => row.cover != null;

  /// A row with a cover is on one line where its list has a column of names.
  bool get _isOnOneLine =>
      _isWide && (!_hasCover || row.columns.any((column) => column != .state));

  bool get _hasMore => input.hasMoreWhile(isPicking: _isPicking);

  int get _seed => row.number ?? row.title.length;

  TrackRowLead get _lead => TrackRowLead(row, isWide: _isWide);

  RowEmphasis get _emphasis {
    // Among rows with a cover on two lines the bars alone tell which one is
    // playing.
    final isPlayingLine =
        row.isPlaying && (!_hasCover || _isOnOneLine) && !_isPicking;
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
    if (_isOnOneLine && _hasMore) return 10;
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
    minHeight: _hasCover && !_isOnOneLine ? CoverRowMeasures.minHeight : 48,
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

  Widget _body() => row.factsBeside && !_isWide
      ? TrackRowWithFactsBeside(row)
      : _isOnOneLine
      ? TrackRowOnOneLine(row, isActive: input.isActive)
      : TrackRowOnTwoLines(row, isWide: _isWide, isActive: input.isActive);

  Widget _more() {
    final isShown = input.showsMore(
      always: row.alwaysShowsMore,
      isPicking: _isPicking,
    );
    final onTap = input.onMore!;
    if (!_isOnOneLine) {
      return RowMoreSlot.besideCover(
        isWide: _isWide,
        isShown: isShown,
        onTap: onTap,
      );
    }
    return RowMoreSlot(look: .bare, gap: 10, isShown: isShown, onTap: onTap);
  }
}
