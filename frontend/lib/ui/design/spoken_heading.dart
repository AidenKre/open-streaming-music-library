import 'package:flutter/widgets.dart';

/// Has a screen reader find [child] among the headings of a page.
class SpokenHeading extends StatelessWidget {
  const SpokenHeading({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Semantics(container: true, header: true, child: child);
}
