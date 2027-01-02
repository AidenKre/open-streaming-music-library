import 'package:flutter/widgets.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Where the parts of the queue stand in one of its places. Rows of a kind are
/// equally high, so that the place of each is known before it is built.
@immutable
class QueueMeasures {
  const QueueMeasures._({
    required this.left,
    required this.right,
    required _RowMeasures row,
    required double textScale,
  }) : _row = row,
       _textScale = textScale;

  factory QueueMeasures.of(
    BuildContext context,
    OsmlLayout layout,
    QueuePlacement placement,
  ) {
    final isWide = layout.atLeast(.wide);
    final (left, right) = switch (placement) {
      .docked => (34.0, 40.0),
      // The column of a wide player has margins of its own, but for the room in
      // which a row reaches past what it says.
      .player when isWide => (8.0, 16.0),
      // Where the page head has its title and the line below it.
      .tab => (PageMargins.compact.left, 24.0),
      .player => (24.0, 24.0),
    };
    return QueueMeasures._(
      left: left,
      right: right,
      row: isWide
          ? _RowMeasures.wide
          : layout.atLeast(.medium)
          ? _RowMeasures.medium
          : _RowMeasures.compact,
      textScale: textScaleOf(context),
    );
  }

  /// The margins of what is no row.
  final double left;
  final double right;

  final _RowMeasures _row;
  final double _textScale;

  /// The margins of a row, which reaches past what it says at both ends.
  double get rowLeft => left - _row.outsideLeft;
  double get rowRight => right - _row.outsideRight;

  double get row => _row.height * _textScale;

  /// Of a heading of a group.
  double get heading => _row.heading * _textScale;

  /// Between a rule and the heading below it.
  double get belowRule => _row.belowRule;

  /// Of the current track with its heading and the rules around it.
  double get current => _row.current * _textScale;
}

enum _RowMeasures {
  compact(
    height: 50,
    heading: 44,
    current: 94,
    outsideLeft: 18,
    outsideRight: 18,
  ),
  medium(
    height: 50,
    heading: 44,
    current: 94,
    outsideLeft: 8,
    outsideRight: 16,
  ),
  wide(
    height: 44,
    heading: 46,
    current: 98,
    outsideLeft: 8,
    outsideRight: 16,
    belowRule: 6,
  );

  const _RowMeasures({
    required this.height,
    required this.heading,
    required this.current,
    required this.outsideLeft,
    required this.outsideRight,
    this.belowRule = 4,
  });

  final double height;
  final double heading;
  final double current;
  final double outsideLeft;
  final double outsideRight;
  final double belowRule;
}

/// How high each row of a queue is, with the heading above it if it has one,
/// and where it begins, counted from the first.
class QueueRowExtents {
  QueueRowExtents(QueueState state, this._measures)
    : _rows = state.rows,
      _headings = {for (final heading in state.headings) heading.index} {
    var end = 0.0;
    for (var index = 0; index < _rows.length; index++) {
      end += extentOf(index);
      _ends.add(end);
    }
  }

  final List<QueueRow> _rows;
  final Set<int> _headings;
  final QueueMeasures _measures;

  /// Where each row ends.
  final _ends = <double>[];

  int get length => _rows.length;

  double get total => _ends.last;

  double _heightOf(int index) =>
      _rows[index].stage == .current ? _measures.current : _measures.row;

  /// With the heading above it.
  double extentOf(int index) =>
      _heightOf(index) + (_headings.contains(index) ? _measures.heading : 0);

  /// Where the row itself begins, below its heading.
  double topOf(int index) => _ends[index] - _heightOf(index);

  /// The first row that ends below [offset], or the last one.
  int firstBelow(double offset) {
    final index = _ends.indexWhere((end) => end > offset);
    return index < 0 ? length - 1 : index;
  }

  /// The last row that begins above [offset], or the first one.
  int lastAbove(double offset) {
    for (var index = length - 1; index > 0; index--) {
      if (topOf(index) < offset) return index;
    }
    return 0;
  }
}
