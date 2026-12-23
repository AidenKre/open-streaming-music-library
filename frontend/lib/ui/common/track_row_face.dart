import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/rule.dart';

import 'row_buttons.dart';
import 'row_ground.dart';
import 'track_row.dart';
import 'track_row_on_one_line.dart';
import 'track_row_on_two_lines.dart';
import 'track_row_parts.dart';

/// How a [TrackRow] is drawn.
class TrackRowFace extends StatelessWidget {
  const TrackRowFace(
    this.row, {
    super.key,
    required this.isWide,
    required this.isHovered,
    required this.isFocused,
    required this.isPressed,
    required this.onMore,
  });

  final TrackRow row;
  final bool isWide;
  final bool isHovered;

  /// Whether the keyboard focus is on the row or on a button in it.
  final bool isFocused;
  final bool isPressed;

  /// Null for a row without '...'.
  final VoidCallback? onMore;

  bool get _isActive => isHovered || isFocused;

  bool get _isPicking => row.tickBox != null;

  bool get _hasCover => row.cover != null;

  /// A compact row gives up the room of '...' while tracks are picked.
  bool get _hasMore => onMore != null && (isWide || !_isPicking);

  /// Picks the marks of the row, so that rows are not drawn alike.
  int get _seed => row.number ?? row.title.length;

  TrackRowLead get _lead => TrackRowLead(row, isWide: isWide);

  RowEmphasis get _emphasis {
    // Among covers the bars alone tell which one is playing.
    final isPlayingLine = row.isPlaying && !_hasCover && !_isPicking;
    if (row.tickBox == .ticked || isPlayingLine) return .full;
    return isHovered ? .faint : .none;
  }

  EdgeInsets get _groundInsets {
    if (isWide) {
      return _hasCover
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(0, 1, 0, 2);
    }
    return _hasCover
        ? const EdgeInsets.symmetric(horizontal: 6)
        : const EdgeInsets.symmetric(horizontal: 8, vertical: 2);
  }

  double get _left {
    if (isWide) return 8;
    return _isPicking || (_hasCover && row.number == null) ? 16 : 18;
  }

  double get _right {
    if (isWide) return _hasMore && !_hasCover ? 10 : 6;
    final edge = row.number == null ? 18.0 : 14.0;
    // The frame of '...' stands 2 pixels inside its target.
    return _hasMore ? edge - 2 : edge;
  }

  @override
  Widget build(BuildContext context) => PressedGround(
    isPressed: isPressed,
    child: RowGround(
      emphasis: _emphasis,
      insets: _groundInsets,
      seed: 12 + _seed,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: _hasCover ? 52 : 48),
        child: Stack(
          fit: StackFit.passthrough,
          clipBehavior: Clip.none,
          children: [
            Padding(
              padding: EdgeInsets.only(left: _left, right: _right),
              child: Row(
                children: [
                  _lead,
                  Expanded(child: _body()),
                  if (_hasMore) _more(),
                ],
              ),
            ),
            if (row.ruled && isWide) _rule(context),
          ],
        ),
      ),
    ),
  );

  Widget _body() => isWide && !_hasCover
      ? TrackRowOnOneLine(row, isActive: _isActive)
      : TrackRowOnTwoLines(row, isWide: isWide, isActive: _isActive);

  /// '...', or its room while it is hidden, so that nothing moves when it
  /// comes.
  Widget _more() {
    final (look, gap) = switch ((isWide, _hasCover)) {
      (false, _) => (RowMoreLook.framed, 4.0),
      (true, true) => (RowMoreLook.framedWide, 8.0),
      (true, false) => (RowMoreLook.bare, 10.0),
    };
    return Visibility(
      visible: !_isPicking && (row.alwaysShowsMore || _isActive),
      maintainSize: true,
      maintainState: true,
      maintainAnimation: true,
      child: Padding(
        padding: EdgeInsets.only(left: gap),
        child: RowMoreButton(look: look, onTap: onMore!),
      ),
    );
  }

  /// The rule runs from the title on. Below a cover it lies a little lower, on
  /// the next row.
  Widget _rule(BuildContext context) => Positioned(
    left: _left + _lead.widthAt(context),
    right: 6,
    bottom: _hasCover ? -8 : -5,
    child: Rule(seed: _seed),
  );
}
