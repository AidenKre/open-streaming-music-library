import 'package:flutter/widgets.dart';

/// Calls [onBuilt] after the frame in which [child] is first built with one.
class ToldWhenBuilt extends StatefulWidget {
  const ToldWhenBuilt({super.key, required this.onBuilt, required this.child});

  /// Null for a part of which nobody needs to know. One that is given later is
  /// called after the frame that brings it.
  final VoidCallback? onBuilt;
  final Widget child;

  @override
  State<ToldWhenBuilt> createState() => _ToldWhenBuiltState();
}

class _ToldWhenBuiltState extends State<ToldWhenBuilt> {
  @override
  void initState() {
    super.initState();
    _tell();
  }

  @override
  void didUpdateWidget(ToldWhenBuilt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onBuilt == null) _tell();
  }

  void _tell() {
    if (widget.onBuilt == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onBuilt?.call();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
