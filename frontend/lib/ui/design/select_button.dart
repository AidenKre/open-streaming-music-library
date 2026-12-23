import 'package:flutter/widgets.dart';

import 'button.dart';
import 'sign.dart';

/// Starts and leaves the select mode of a list: 'Select' with
/// [OsmlSign.unticked], and while [isSelecting] a [ButtonKind.quiet] 'Cancel'
/// with [OsmlSign.close]. It is a [ButtonSize.small] one, equally wide in both
/// modes.
class SelectButton extends StatelessWidget {
  const SelectButton({
    super.key,
    required this.isSelecting,
    this.enabled = true,
    required this.onTap,
  });

  final bool isSelecting;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Called for a press in either mode.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
