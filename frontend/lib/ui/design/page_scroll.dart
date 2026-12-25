import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'page_spec.dart';

/// How much of the height of a page its head takes, as it was laid out last.
class PageHeadExtents {
  /// The room above the head, that of the padding of the window.
  double padding = 0;

  /// The whole header, with the [padding].
  double header = 0;

  /// What stays of the header when the rest has scrolled away, with the
  /// [padding]; 0 when nothing does.
  double staying = 0;

  /// What stays while the slim head is shown, with the [padding]; null for a
  /// page without one.
  double? withSlimHead;

  /// Whether the page itself draws the end of the header.
  bool hasOwnEnd = false;

  /// Whether the slim head is shown at the scroll [offset]: once all of the
  /// header is out of sight, but for what stays of it, or with an end of the
  /// page's own once that has come up to the lower edge of the slim head.
  bool isSlimAt(double offset) => switch (withSlimHead) {
    null => false,
    // The end of a short list is this very offset, but for its rounding.
    final height when hasOwnEnd =>
      offset > 0 && offset >= header - height - precisionErrorTolerance,
    _ => offset > header - staying,
  };

  double _offsetOf(PageStart place) => switch (place) {
    StartByBody() => 0,
    StartAtOffset(:final offset) => offset,
    StartAtRow(:final row, :final rowHeight, :final before) =>
      header +
          before +
          row * rowHeight -
          math.max(padding, withSlimHead ?? staying),
  };
}

/// The scroll offset of a page. It opens at a place, and goes to another one
/// within the layout of a frame, when the height of all on the page is known.
/// A page that awaits its list stands at its top until it has that, and gives
/// the place up when it is scrolled before.
class PageScrollController extends ScrollController {
  PageScrollController({required PageStart start, required bool awaitsList})
    : _landing = start is StartByBody ? null : start,
      _awaitsList = awaitsList,
      super(
        // Near enough for the first try at the layout.
        initialScrollOffset: PageHeadExtents()._offsetOf(start),
        // The frame of the app keeps it, not the route.
        keepScrollOffset: false,
      );

  final head = PageHeadExtents();

  /// Where the next layout with the list puts the page; null while it stays
  /// where it is.
  PageStart? _landing;

  /// As [PageSpec.awaitsList] says.
  bool _awaitsList;
  set awaitsList(bool value) {
    if (value == _awaitsList) return;
    _awaitsList = value;
    // A list that is awaited again comes back where it is now.
    if (value ? place : _landing case final place?) land(place);
  }

  /// Where the page is, or is to be once its list is there.
  PageStart get place => _landing ?? StartAtOffset(offset);

  /// The offset of [place], as the page was laid out last.
  double get wantedOffset => head._offsetOf(place);

  /// Goes to [place], in this frame unless the page awaits its list, and ends a
  /// scroll that is going on. It may be called while the tree is built.
  void land(PageStart place) {
    _landing = place;
    for (final position in positions) {
      (position as _PagePosition)._layOutAgain();
    }
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _PagePosition(
    this,
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
  );
}

class _PagePosition extends ScrollPositionWithSingleContext {
  _PagePosition(
    this._controller, {
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
  });

  final PageScrollController _controller;

  /// How often one landing may correct the offset. The end of a list whose rows
  /// are not all built is a guess, which gets better with each try.
  static const _mostCorrections = 5;
  int _corrections = 0;

  void _layOutAgain() {
    notifyListeners();
    // This tells other widgets of the end of the scroll, which they may not
    // hear while the tree is built.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (activity?.isScrolling ?? false) goIdle();
    });
  }

  @override
  void didUpdateScrollPositionBy(double delta) {
    // The layout corrects the offset without this, so the page was scrolled.
    _controller._landing = null;
    super.didUpdateScrollPositionBy(delta);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (_controller._landing case final place?) {
      final offset = _controller._awaitsList
          ? minScrollExtent
          : clampDouble(
              _controller.head._offsetOf(place),
              minScrollExtent,
              maxScrollExtent,
            );
      if (offset != pixels && _corrections < _mostCorrections) {
        _corrections++;
        correctPixels(offset);
        return false;
      }
      if (!_controller._awaitsList) _controller._landing = null;
      _corrections = 0;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
