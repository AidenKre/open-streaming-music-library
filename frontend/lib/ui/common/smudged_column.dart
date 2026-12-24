import 'package:flutter/widgets.dart';

/// [child] at the top of a page, in the middle and at most 600 pixels wide,
/// over printed [smudges].
class SmudgedColumn extends StatelessWidget {
  const SmudgedColumn({super.key, required this.smudges, required this.child});

  final List<Positioned> smudges;
  final Widget child;

  static const _side = 16.0;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      ...smudges,
      Align(
        alignment: .topCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600 + 2 * _side),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _side),
            child: child,
          ),
        ),
      ),
    ],
  );
}
