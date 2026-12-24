import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/navigation.dart';

/// Keeps the root of [tab] at the height it was last shown at while another
/// page is shown. A page without the frame's top bar has more height; a root
/// that got it too would scroll less far and lose its place at its end.
class TabRootPlace extends ConsumerWidget {
  const TabRootPlace({super.key, required this.tab, required this.child});

  final ShellTab tab;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _HeldHeight(
    isHeld: ref.watch(
      navigationProvider.select(
        (now) => now.tab != tab || now.pages.isNotEmpty,
      ),
    ),
    child: child,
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
