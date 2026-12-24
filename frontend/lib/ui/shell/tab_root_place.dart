import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';

/// Keeps the root of a tab where it stands below the top bar of the frame, and
/// at the height it was last shown at, while it [isHeld]: as long as another
/// page is shown, or slides over it. A page without the frame's top bar has
/// more height; a root that got it too would move up, scroll less far and lose
/// its place at its end.
class TabRootPlace extends StatelessWidget {
  const TabRootPlace({
    super.key,
    required this.isHeld,
    required this.topBar,
    required this.child,
  });

  final bool isHeld;

  /// Where the frame has a top bar now.
  final FrameTopBar topBar;

  final Widget child;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isWide = layout.atLeast(.wide);
      final isBarAway = isHeld && !topBar.isShown(isWide: isWide);
      final barPlace =
          MediaQuery.paddingOf(context).top +
          FrameTopBar.heightOf(isWide: isWide);
      return Padding(
        padding: EdgeInsets.only(top: isBarAway ? barPlace : 0),
        child: MediaQuery.removePadding(
          context: context,
          removeTop: isBarAway,
          child: _HeldHeight(isHeld: isHeld, child: child),
        ),
      );
    },
  );
}

class _HeldHeight extends SingleChildRenderObjectWidget {
  const _HeldHeight({required this.isHeld, required super.child});

  final bool isHeld;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeldHeight(isHeld);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeldHeight renderObject,
  ) => renderObject.isHeld = isHeld;
}

class _RenderHeldHeight extends RenderProxyBox {
  _RenderHeldHeight(this._isHeld);

  bool _isHeld;
  Size? _shown;

  set isHeld(bool value) {
    if (value == _isHeld) return;
    _isHeld = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final shown = _shown;
    // At another width the lines break elsewhere, so no place is kept.
    final isKept = _isHeld && shown != null && shown.width == size.width;
    if (!isKept) _shown = size;
    child!.layout(BoxConstraints.tight(_shown!));
  }
}
