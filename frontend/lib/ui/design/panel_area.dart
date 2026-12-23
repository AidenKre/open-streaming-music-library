import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// What a panel leaves clear at the bottom of the window: [bar] is the height
/// of the frame's bar with its tabs, [tabs] that of the tabs alone.
typedef ClearHeights = ({double bar, double tabs});

/// How a page shows while panels are open above it.
enum PageCover {
  /// Live, as no panel is open.
  none,

  /// As a still picture.
  sharp,

  /// As a still picture, blurred.
  blurred,
}

/// Where the panels of a frame open: the sheets, the dialogs and the item menu.
/// The frame owns one and gives it to its pages.
///
/// One that no frame owns works too: its [clearHeights] stay 0.
class PanelArea {
  static const ClearHeights _noHeights = (bar: 0, tabs: 0);

  ClearHeights _barHeights = _noHeights;
  bool _isBarCovered = false;
  final _clearHeights = ValueNotifier(_noHeights);

  /// The open panels, the top one last.
  final _panels = <_EnteredPanel>[];
  final _pageCover = ValueNotifier(PageCover.none);
  final _isPlayerCovered = ValueNotifier(false);

  /// Both are 0 until the frame tells them, and while its bar is covered.
  ValueListenable<ClearHeights> get clearHeights => _clearHeights;

  /// What the open panels ask for together: [PageCover.blurred] when one of
  /// them does.
  ValueListenable<PageCover> get pageCover => _pageCover;

  /// Whether an open panel lies over the part of the bar above its tabs, where
  /// the mini player is. For as long, whoever draws the bar hides that part
  /// from a screen reader and keeps the keyboard focus out of it.
  ValueListenable<bool> get isPlayerCovered => _isPlayerCovered;

  /// Takes the heights of the frame's bar, also while that is covered.
  void setHeights({required double bar, required double tabs}) {
    _barHeights = (bar: bar, tabs: tabs);
    _updateClearHeights();
  }

  /// Takes whether a page above the frame covers its bar.
  void setBarCovered(bool covered) {
    _isBarCovered = covered;
    _updateClearHeights();
  }

  void _updateClearHeights() =>
      _clearHeights.value = _isBarCovered ? _noHeights : _barHeights;

  /// Puts a panel above those that are open, until it leaves, is cancelled or
  /// is removed. A panel may enter and leave while the tree is built.
  ///
  /// [cancel] closes the panel as its Cancel does and answers whether it went:
  /// false when it may not be left now. [remove] takes it away in any case.
  /// [coversPlayer] is what the panel means for [isPlayerCovered].
  OpenPanel enter({
    required bool blursPage,
    required bool coversPlayer,
    required bool Function() cancel,
    required VoidCallback remove,
  }) {
    final panel = _EnteredPanel(
      this,
      blursPage: blursPage,
      coversPlayer: coversPlayer,
      cancel: cancel,
      remove: remove,
    );
    _panels.add(panel);
    _updateCovers();
    return panel;
  }

  void _leave(_EnteredPanel panel) {
    if (_panels.remove(panel)) _updateCovers();
  }

  void _updateCovers() {
    _pageCover.value = switch (_panels) {
      [] => PageCover.none,
      _ when _panels.any((panel) => panel.blursPage) => PageCover.blurred,
      _ => PageCover.sharp,
    };
    _isPlayerCovered.value = _panels.any((panel) => panel.coversPlayer);
  }

  /// Cancels every open panel, the top one first, and answers whether all are
  /// gone. One that may not be left stays, and those below it are still asked.
  /// While a panel is being cancelled it is not asked again.
  bool close() {
    for (final panel in _panels.reversed.toList()) {
      // It may have gone with one above it.
      if (_panels.contains(panel)) panel.cancelUnlessUnderWay();
    }
    return _panels.isEmpty;
  }

  /// Removes every open panel, without asking it. The frame calls this when it
  /// leaves the tree. Nothing can be removed while the tree is locked, so the
  /// panels go when the frame that is being drawn has ended.
  void dispose() => SchedulerBinding.instance.addPostFrameCallback((_) {
    while (_panels.isNotEmpty) {
      final panel = _panels.last..leave();
      panel.remove();
    }
  });
}

/// A panel in a [PanelArea].
abstract interface class OpenPanel {
  /// Tells the area that the panel is gone. Does nothing when the area knows.
  void leave();
}

class _EnteredPanel implements OpenPanel {
  _EnteredPanel(
    this._area, {
    required this.blursPage,
    required this.coversPlayer,
    required this.cancel,
    required this.remove,
  });

  final PanelArea _area;
  final bool blursPage;
  final bool coversPlayer;
  final bool Function() cancel;
  final VoidCallback remove;
  bool _isBeingCancelled = false;

  void cancelUnlessUnderWay() {
    if (_isBeingCancelled) return;
    _isBeingCancelled = true;
    try {
      if (cancel()) leave();
    } finally {
      _isBeingCancelled = false;
    }
  }

  @override
  void leave() => _area._leave(this);
}
