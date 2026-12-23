import 'package:flutter/widgets.dart';

/// Turns one thing on or off: at the left a tick box and its word, '[√] On' or
/// '[ ] Off'. It is equally large in both, so its box stays where it is.
///
/// It shows what [isOn] says, and a press only reports. A screen reader finds
/// a switch named [label] that is on or off.
class Switch extends StatelessWidget {
  const Switch({
    super.key,
    required this.label,
    required this.isOn,
    required this.onChanged,
    this.enabled = true,
    this.lockedBecause,
  }) : assert(lockedBecause != '', 'A locked switch says why.');

  /// What it turns on: 'Rediscover'. It is spoken and not drawn.
  final String label;
  final bool isOn;

  /// Called with the other state than [isOn].
  final ValueChanged<bool> onChanged;

  /// Whether it can be changed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Why it cannot be changed, a sentence in a line below it; null while it is
  /// not locked. A locked one takes no press and no focus either.
  final String? lockedBecause;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
