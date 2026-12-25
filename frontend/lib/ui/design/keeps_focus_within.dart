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
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
