import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'page_spec.dart';

/// How much of the height of a page its head takes, as it was laid out last.
class PageHeadExtents {
  /// The whole header, with the room above it for the padding of the window.
  double header = 0;

  /// What stays of the header when the rest has scrolled away, with that room;
  /// 0 when nothing does.
  double staying = 0;

  /// What stays while the slim head is shown, with that room; null for a page
  /// without one.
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
}

/// The scroll offset of a page. It opens at one, and goes to another within the
/// layout of a frame, when the height of all on the page is known. A page that
/// awaits its list stands at its top until it has that, and gives the offset it
/// is to have up when it is scrolled before.
class PageScrollController extends ScrollController {
  PageScrollController({required PageStart start, required bool awaitsList})
    : _landing = _offsetOf(start),
      _awaitsList = awaitsList,
      super(
        initialScrollOffset: _offsetOf(start) ?? 0,
        // The frame of the app keeps it, not the route.
        keepScrollOffset: false,
      );

  static double? _offsetOf(PageStart start) => switch (start) {
    StartByBody() => null,
    StartAtOffset(:final offset) => offset,
  };

  final head = PageHeadExtents();

  /// Where the next layout with the list puts the page; null while it stays
  /// where it is.
  double? _landing;

  /// As [PageSpec.awaitsList] says.
  bool _awaitsList;
  set awaitsList(bool value) {
    if (value == _awaitsList) return;
    _awaitsList = value;
    // A list that is awaited again comes back where it is now.
    if (value ? wantedOffset : _landing case final offset?) land(offset);
  }

  /// Where the page is, or is to be once its list is there.
  double get wantedOffset => _landing ?? offset;

  /// Goes to [offset], in this frame unless the page awaits its list, and ends
  /// a scroll that is going on. It may be called while the tree is built.
  void land(double offset) {
    _landing = offset;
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
    if (_controller._landing case final landing?) {
      final offset = _controller._awaitsList
          ? minScrollExtent
          : clampDouble(landing, minScrollExtent, maxScrollExtent);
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
