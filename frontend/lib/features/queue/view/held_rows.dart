import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_measures.dart';

/// What of the rows is on screen, as a report to the view model.
typedef ShownRows = ({int first, double offset, int last});

/// Where the scroll view stood when the last [ShownRows] were read.
typedef _Reading = ({double pixels, double partTop, bool isPartBelowTop});

/// Moves the scroll view that the rows of the queue stand in to the place that
/// the state names, within the layout of the frame that brings the rows. A
/// finger or a fling that moves the list goes on from there.
class HeldRows {
  /// The sliver with the rows alone.
  final rowsKey = GlobalKey();

  late ScrollPosition position;
  late QueueRowExtents _extents;

  /// How much of the scroll view is covered at its top and its bottom.
  double topInset = 0;
  double bottomInset = 0;

  /// Where the next layout puts the rows; null while they stay.
  QueuePlace? _wanted;

  /// Whether a queue that begins with its current track is shown from the top
  /// of the scroll view, with what stands above the rows.
  bool _opensAtTop = true;

  /// Null until the rows of this queue were drawn once.
  _Reading? _reading;

  double _partTop = 0;
  double _rowsTop = 0;
  double _covered = 0;

  /// The next layout has rows as in [extents], and the list then stands at
  /// [place], or where it is without one.
  void put(QueueRowExtents extents, QueuePlace? place) {
    _extents = extents;
    _wanted = place;
  }

  /// The rows to come are those of another queue than the ones before.
  void begin({required bool atTop}) {
    _reading = null;
    _opensAtTop = atTop;
  }

  /// By how much the scroll view has to be moved after the layout of the part,
  /// which begins at [partTop] and ends at [partEnd].
  double _correctionAfter({
    required double partTop,
    required double partEnd,
    required double covered,
    required double viewport,
  }) {
    final rows = rowsKey.currentContext!.findRenderObject()! as RenderSliver;
    final rowsTop = rows.constraints.precedingScrollExtent;
    _partTop = partTop;
    _rowsTop = rowsTop;
    _covered = math.max(topInset, covered);
    final wanted = _wanted;
    if (wanted == null) return 0;
    _wanted = null;
    final target = _targetOf(wanted, rowsTop - partTop);
    final by = target - position.pixels;
    if (by.abs() < precisionErrorTolerance) return 0;
    // The list only estimates how high its rows are together.
    final rowsHeight = rows.geometry!.scrollExtent;
    final contentEnd = partEnd - rowsHeight + _extents.total + bottomInset;
    final end = math.max(0.0, contentEnd - viewport);
    return clampDouble(target, 0, end) - position.pixels;
  }

  double _targetOf(QueuePlace place, double rowsInPart) {
    final reading = _reading;
    if (reading == null) {
      if (_opensAtTop && place == const QueuePlace(0, 0)) return 0;
      return _partTop + rowsInPart + _placeInRows(place) - _covered;
    }
    // What stands above the part must not move for it while that is on screen.
    final partTop = reading.isPartBelowTop ? reading.partTop : _partTop;
    // Scrolled since the last report: the state does not know of it yet.
    final scrolled = position.pixels - reading.pixels;
    return partTop + rowsInPart + _placeInRows(place) - _covered + scrolled;
  }

  double _placeInRows(QueuePlace place) =>
      _extents.topOf(place.index) + place.offset;

  /// The rows on screen as they were laid out last.
  ShownRows read() {
    final pixels = position.pixels;
    final top = pixels + _covered;
    _reading = (
      pixels: pixels,
      partTop: _partTop,
      isPartBelowTop: _partTop > top,
    );
    final bottom = pixels + position.viewportDimension - bottomInset;
    final first = _extents.firstBelow(top - _rowsTop);
    return (
      first: first,
      offset: top - _rowsTop - _extents.topOf(first),
      last: math.max(first, _extents.lastAbove(bottom - _rowsTop)),
    );
  }
}

/// The part of the queue with the rows, [sliver], which [held] keeps in place.
class HeldRowsSliver extends SingleChildRenderObjectWidget {
  const HeldRowsSliver({super.key, required this.held, required Widget sliver})
    : super(child: sliver);

  final HeldRows held;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeldRows(held);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      // The place that the rows are to have may be another one.
      renderObject.markNeedsLayout();
}

class _RenderHeldRows extends RenderProxySliver {
  _RenderHeldRows(this._held);

  final HeldRows _held;

  @override
  void performLayout() {
    super.performLayout();
    if (geometry!.scrollOffsetCorrection != null) return;
    final correction = _held._correctionAfter(
      partTop: constraints.precedingScrollExtent,
      partEnd: constraints.precedingScrollExtent + geometry!.scrollExtent,
      covered: constraints.overlap,
      viewport: constraints.viewportMainAxisExtent,
    );
    if (correction != 0) {
      geometry = SliverGeometry(scrollOffsetCorrection: correction);
    }
  }
}
