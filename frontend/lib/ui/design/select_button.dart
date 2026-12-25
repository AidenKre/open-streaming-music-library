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
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    // In a line lower than the touch target the frame would lose its edges.
    clipBehavior: Clip.none,
    children: [
      // Shows nothing: the wider of the two makes the room for both.
      IndexedStack(index: null, children: [_select]),
      Positioned(left: 0, right: 0, child: isSelecting ? _cancel : _select),
    ],
  );

  Button get _select => Button(
    label: 'Select',
    size: .small,
    sign: .unticked,
    enabled: enabled,
    onTap: onTap,
  );

  Button get _cancel => Button(
    label: 'Cancel',
    kind: .quiet,
    size: .small,
    sign: .close,
    enabled: enabled,
    onTap: onTap,
  );
}
