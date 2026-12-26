import 'package:flutter/widgets.dart';

/// Takes the keyboard focus when the part of [child] that has it goes or is
/// turned off. Without this it falls to the part that had it before, which can
/// be a button that must not take the next Enter.
///
/// It is no stop of Tab, which goes on from here to the parts inside.
class KeepsFocusWithin extends StatefulWidget {
  const KeepsFocusWithin({super.key, required this.child});

  final Widget child;

  @override
  State<KeepsFocusWithin> createState() => _KeepsFocusWithinState();
}

class _KeepsFocusWithinState extends State<KeepsFocusWithin> {
  final _place = FocusNode(skipTraversal: true);

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focusMoved);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusMoved);
    _place.dispose();
    super.dispose();
  }

  /// Makes this the part that had the focus last before the one that has it.
  void _focusMoved() {
    if (!_place.hasFocus || _place.hasPrimaryFocus) return;
    final focused = FocusManager.instance.primaryFocus!;
    _place.requestFocus();
    focused.requestFocus();
  }

  @override
  Widget build(BuildContext context) =>
      Focus(focusNode: _place, includeSemantics: false, child: widget.child);
}
