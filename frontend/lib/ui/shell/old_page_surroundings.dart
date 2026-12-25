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
class OldPageSurroundings extends StatelessWidget {
  const OldPageSurroundings({super.key, required this.child});

  static const _leastHeight = 240.0;

  final Widget child;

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
          child: LayoutBuilder(
            builder: (context, constraints) {
              final height = max(constraints.maxHeight, _leastHeight);
              return OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: height,
                maxHeight: height,
                child: ShellChromeInsets(
                  top: 0,
                  bottom: covered + height - constraints.maxHeight,
                  child: child,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
