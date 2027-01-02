import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Tells what it builds whether any of it can be seen in the scroll view it
/// stands in; without one it always can. It is found out after layout, so the
/// first frame is built as out of view.
class InView extends StatefulWidget {
  const InView({super.key, required this.builder});

  /// What it gets has to be of the same size either way.
  final Widget Function(BuildContext context, bool isInView) builder;

  @override
  State<InView> createState() => _InViewState();
}

class _InViewState extends State<InView> {
  ScrollPosition? _position;
  bool _isInView = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (position == _position) return;
    _position?.removeListener(_checkAfterLayout);
    _position = position?..addListener(_checkAfterLayout);
  }

  @override
  void dispose() {
    _position?.removeListener(_checkAfterLayout);
    super.dispose();
  }

  /// A position also moves during layout, when nothing may be built.
  void _checkAfterLayout() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _check());

  void _check() {
    if (!mounted) return;
    final isInView = _isSeen();
    if (isInView != _isInView) setState(() => _isInView = isInView);
  }

  bool _isSeen() {
    final position = _position;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (position == null || viewport == null) return true;
    final top = viewport.getOffsetToReveal(box, 0).offset - position.pixels;
    return top < position.viewportDimension && top + box.size.height > 0;
  }

  @override
  Widget build(BuildContext context) {
    // A new size of the window moves it without a scroll.
    MediaQuery.sizeOf(context);
    _checkAfterLayout();
    return widget.builder(context, _isInView);
  }
}
