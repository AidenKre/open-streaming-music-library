import 'package:flutter/widgets.dart';

import 'row_buttons.dart';
import 'row_ground.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'track_row.dart';
import 'track_row_on_one_line.dart';
import 'track_row_on_two_lines.dart';
import 'track_row_parts.dart';

/// How a [TrackRow] is drawn.
class TrackRowFace extends StatelessWidget {
  const TrackRowFace(this.row, this.input, {super.key});

  final TrackRow row;
  final RowInput input;

  bool get _isWide => input.isWide;

  bool get _isPicking => row.tickBox != null;

  bool get _hasCover => row.cover != null;

  /// A compact row gives up the room of '...' while tracks are picked.
  bool get _hasMore => input.onMore != null && (_isWide || !_isPicking);

  int get _seed => row.number ?? row.title.length;

  TrackRowLead get _lead => TrackRowLead(row, isWide: _isWide);

  RowEmphasis get _emphasis {
    // Among covers the bars alone tell which one is playing.
    final isPlayingLine = row.isPlaying && !_hasCover && !_isPicking;
    return isPlayingLine ? .full : input.emphasisOf(row.tickBox);
  }

  EdgeInsets get _groundInsets {
    if (_isWide) {
      return _hasCover
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(0, 1, 0, 2);
    }
    return _hasCover
        ? const EdgeInsets.symmetric(horizontal: 6)
        : const EdgeInsets.symmetric(horizontal: 8, vertical: 2);
  }

  double get _left {
    if (_isWide) return 8;
    return _isPicking || (_hasCover && row.number == null) ? 16 : 18;
  }

  double get _right {
    if (_isWide) return _hasMore && !_hasCover ? 10 : 6;
    final edge = row.number == null ? 18.0 : 14.0;
    // The frame of '...' stands 2 pixels inside its target.
    return _hasMore ? edge - 2 : edge;
  }

  @override
  Widget build(BuildContext context) => RowFrame(
    isPressed: input.isPressed,
    emphasis: _emphasis,
    groundInsets: _groundInsets,
    seed: _seed,
    minHeight: _hasCover ? 52 : 48,
    // It runs from the title on. Below a cover it lies a little lower, on the
    // next row.
    rule: row.ruled && _isWide
        ? (
            left: _left + _lead.widthAt(context),
            right: 6,
            bottom: _hasCover ? -8 : -5,
          )
        : null,
    child: Padding(
      padding: EdgeInsets.only(left: _left, right: _right),
      child: Row(
        children: [
          _lead,
          Expanded(child: _body()),
          if (_hasMore) _more(),
        ],
      ),
    ),
  );

  Widget _body() => _isWide && !_hasCover
      ? TrackRowOnOneLine(row, isActive: input.isActive)
      : TrackRowOnTwoLines(row, isWide: _isWide, isActive: input.isActive);

  Widget _more() {
    final (look, gap) = switch ((_isWide, _hasCover)) {
      (false, _) => (RowMoreLook.framed, 4.0),
      (true, true) => (RowMoreLook.framedWide, 8.0),
      (true, false) => (RowMoreLook.bare, 10.0),
    };
    return RowMoreSlot(
      look: look,
      gap: gap,
      isShown: !_isPicking && (row.alwaysShowsMore || input.isActive),
      onTap: input.onMore!,
    );
  }
}
