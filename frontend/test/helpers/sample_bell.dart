import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/sign.dart';

void _ignore() {}

/// The bell of the frame, with the [count] of what is new when there is any.
class SampleBell extends StatelessWidget {
  const SampleBell({super.key, this.count});

  final int? count;

  @override
  Widget build(BuildContext context) => switch (count) {
    final count? => _AtMost(
      64,
      child: Button(
        label: '$count',
        kind: .primary,
        sign: .notifications,
        onTap: _ignore,
      ),
    ),
    null => const SizedBox(
      width: 44,
      height: 44,
      child: Center(child: Sign(.notifications, label: 'Notifications')),
    ),
  };
}

/// A button that is narrower than it would be by itself: [width] pixels, and
/// more where the text is large.
class _AtMost extends StatelessWidget {
  const _AtMost(this.width, {required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxWidth: MediaQuery.textScalerOf(context).scale(width),
    ),
    child: child,
  );
}
