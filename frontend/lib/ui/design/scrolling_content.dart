import 'package:flutter/widgets.dart';

import 'scrollbar.dart';

/// What stands on a paper that has less room than it may need: [child] inside
/// [padding], as high as it is. Where there is less room it scrolls, with an
/// [OsmlScrollbar] once a mouse or a trackpad is over it.
class ScrollingContent extends StatefulWidget {
  const ScrollingContent({
    super.key,
    this.padding = EdgeInsets.zero,
    required Widget this.child,
  }) : slivers = const [];

  /// With [slivers] in the place of one child, of which only those in view are
  /// built.
  const ScrollingContent.slivers({
    super.key,
    this.padding = EdgeInsets.zero,
    required this.slivers,
  }) : child = null;

  final EdgeInsets padding;

  /// Null where there are [slivers].
  final Widget? child;
  final List<Widget> slivers;

  @override
  State<ScrollingContent> createState() => _ScrollingContentState();
}

class _ScrollingContentState extends State<ScrollingContent> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OsmlScrollbar(
    controller: _controller,
    shownAtFirst: false,
    child: switch (widget.child) {
      final child? => SingleChildScrollView(
        controller: _controller,
        padding: widget.padding,
        child: child,
      ),
      null => CustomScrollView(
        controller: _controller,
        shrinkWrap: true,
        slivers: [
          SliverPadding(
            padding: widget.padding,
            sliver: SliverMainAxisGroup(slivers: widget.slivers),
          ),
        ],
      ),
    },
  );
}
