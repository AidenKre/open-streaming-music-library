import 'package:flutter/foundation.dart';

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
  /// Both are 0 until the frame tells them, and while its bar is covered.
  ValueListenable<ClearHeights> get clearHeights => throw UnimplementedError();

  /// What the open panels ask for together: [PageCover.blurred] when one of
  /// them does.
  ValueListenable<PageCover> get pageCover => throw UnimplementedError();

  /// Takes the heights of the frame's bar, also while that is covered.
  void setHeights({required double bar, required double tabs}) =>
      throw UnimplementedError();

  /// Takes whether a page above the frame covers its bar.
  void setBarCovered(bool covered) => throw UnimplementedError();

  /// Puts a panel above those that are open, until it leaves, is cancelled or
  /// is removed. A panel may enter and leave while the tree is built.
  ///
  /// [cancel] closes the panel as its Cancel does and answers whether it went:
  /// false when it may not be left now. [remove] takes it away in any case.
  OpenPanel enter({
    required bool blursPage,
    required bool Function() cancel,
    required VoidCallback remove,
  }) => throw UnimplementedError();

  /// Cancels every open panel, the top one first, and answers whether all are
  /// gone. One that may not be left stays, and those below it are still asked.
  /// While a panel is being cancelled it is not asked again.
  bool close() => throw UnimplementedError();

  /// Removes every open panel, without asking it. The frame calls this when it
  /// leaves the tree. Nothing can be removed while the tree is locked, so the
  /// panels go when the frame that is being drawn has ended.
  void dispose() => throw UnimplementedError();
}

/// A panel in a [PanelArea].
abstract interface class OpenPanel {
  /// Tells the area that the panel is gone. Does nothing when the area knows.
  void leave();
}
