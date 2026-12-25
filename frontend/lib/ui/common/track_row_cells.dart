import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'row_lines.dart';
import 'track_row.dart';

/// What stands on the line of a `TrackRow`, from left to right. The actions lie
/// over the end of the others.
enum TrackRowCell {
  title,
  artist,
  album,
  state,
  actions;

  static TrackRowCell of(TrackColumn column) => switch (column) {
    .artist => .artist,
    .album => .album,
    .state => .state,
  };
}

/// Places the cells of a `TrackRow` in columns on one line.
///
/// Each column begins where it does at rest, whatever the row says and whether
/// or not its actions are shown. The actions end at the right edge. Where they
/// would lie over the state and it [holdsState], they end before it. A cell
/// they reach is cut at them, and has no width where too little is left.
class TrackRowCells extends MultiChildLayoutDelegate {
  TrackRowCells({
    required this.columnWidth,
    required this.columns,
    required this.titleGap,
    required this.holdsState,
  });

  /// From the start of one column to the start of the next.
  final double columnWidth;

  /// Those after the title, from left to right.
  final List<TrackColumn> columns;

  /// After the title, to the next column.
  final double titleGap;

  /// Whether the state has something to press, so that nothing may cover it.
  final bool holdsState;

  static const _height = 44.0;

  /// After the artist and the album.
  static const _gap = 10.0;

  /// Before the actions, and after them where they end before the state.
  static const _actionsGap = 6.0;

  /// They stand this much above the middle of the row.
  static const _actionsLift = 2.0;

  /// The least width in which a cell that the actions reach is of use.
  static const _leastCell = 60.0;

  double get _stateLeft => (1 + columns.indexOf(.state)) * columnWidth;

  @override
  Size getSize(BoxConstraints constraints) =>
      constraints.constrain(Size(constraints.maxWidth, _height));

  @override
  void performLayout(Size size) {
    final heldWidth = holdsState
        ? _place(.state, _stateLeft, size.width - _stateLeft, size)
        : null;
    final open = _placeActions(size, heldWidth);

    final titleWidth = columns.isEmpty ? size.width : columnWidth - titleGap;
    _place(.title, 0, _cut(0, titleWidth, open), size);
    for (final (index, column) in columns.indexed) {
      if (column == .state && holdsState) continue;
      final left = (1 + index) * columnWidth;
      final width = column == .state ? size.width - left : columnWidth - _gap;
      _place(.of(column), left, _cut(left, width, open), size);
    }
  }

  /// Gives the room before the actions, all of it while they are not shown. The
  /// state, where they may not cover it, is [heldWidth] pixels wide.
  double _placeActions(Size size, double? heldWidth) {
    if (!hasChild(TrackRowCell.actions)) return size.width;
    final beforeState = _stateLeft - _actionsGap;
    final atEnd = heldWidth == null
        ? LinesBesideActions.actionsShare * size.width - _actionsGap
        : size.width - _stateLeft - heldWidth - _actionsGap;
    final actions = _layOut(
      .actions,
      heldWidth == null ? atEnd : math.max(beforeState, atEnd),
    );
    final isShown = actions.width > 0;
    final right = actions.width <= atEnd ? size.width : beforeState;
    final left = right - actions.width;
    positionChild(
      TrackRowCell.actions,
      Offset(left, (size.height - actions.height) / 2 - _actionsLift),
    );
    return isShown ? left - _actionsGap : size.width;
  }

  /// The part of a cell [width] pixels wide that is not beyond [open].
  static double _cut(double left, double width, double open) {
    final uncovered = open - left;
    if (uncovered >= width) return width;
    return uncovered < _leastCell ? 0 : uncovered;
  }

  /// Gives how wide [cell] is, of at most [width] pixels.
  double _place(TrackRowCell cell, double left, double width, Size size) {
    final laidOut = _layOut(cell, width);
    positionChild(cell, Offset(left, (size.height - laidOut.height) / 2));
    return laidOut.width;
  }

  Size _layOut(TrackRowCell cell, double width) => layoutChild(
    cell,
    BoxConstraints(maxWidth: math.max(0, width), maxHeight: _height),
  );

  @override
  bool shouldRelayout(TrackRowCells old) =>
      columnWidth != old.columnWidth ||
      titleGap != old.titleGap ||
      holdsState != old.holdsState ||
      !listEquals(columns, old.columns);
}
