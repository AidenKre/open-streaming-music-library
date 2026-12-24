import 'dart:math';

import 'package:flutter/material.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';

/// What the old pages need around them in the frame: a [Scaffold], which shows
/// the messages of those without one, and the [ShellChromeInsets]. The bars of
/// the frame take their own room, so the insets hold only what lies over the
/// end of a page. The messages stand above that.
///
/// The old pages have parts that do not scroll, for which a very low window
/// has no room. There a page is higher than its place, and the insets hold also
/// what is cut off.
class OldPageSurroundings extends StatefulWidget {
  const OldPageSurroundings({super.key, required this.child});

  final Widget child;

  @override
  State<OldPageSurroundings> createState() => _OldPageSurroundingsState();
}

class _OldPageSurroundingsState extends State<OldPageSurroundings> {
  /// How much of the page was cut off in the last frame. A [LayoutBuilder]
  /// would know it at once, but builds the pages when the bar of the frame,
  /// which they change, may already be laid out.
  double _cutOff = 0;

  void _noteRoom(Size room) {
    final cutOff = max(0.0, _AtLeastHigh.height - room.height);
    if (cutOff != _cutOff) setState(() => _cutOff = cutOff);
  }

  @override
  Widget build(BuildContext context) {
    final covered = MediaQuery.paddingOf(context).bottom;
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        snackBarTheme: theme.snackBarTheme.copyWith(
          behavior: SnackBarBehavior.floating,
          insetPadding: EdgeInsets.fromLTRB(16, 8, 16, covered + 8),
        ),
      ),
      child: Scaffold(
        body: ClipRect(
          child: MeasuredSize(
            onChange: _noteRoom,
            child: CustomSingleChildLayout(
              delegate: const _AtLeastHigh(),
              child: ShellChromeInsets(
                top: 0,
                bottom: covered + _cutOff,
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fills the room from its top, and reaches out of it at the bottom where it is
/// lower than [height].
class _AtLeastHigh extends SingleChildLayoutDelegate {
  const _AtLeastHigh();

  static const height = 240.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints room) =>
      BoxConstraints.tightFor(
        width: room.maxWidth,
        height: max(room.maxHeight, height),
      );

  @override
  bool shouldRelayout(_AtLeastHigh old) => false;
}
