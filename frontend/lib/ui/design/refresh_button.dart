import 'package:flutter/widgets.dart';

import 'box.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';

const _label = 'Refresh';

/// Reads again what a page shows. A square of 44 pixels in a typed frame, with
/// [OsmlSign.refresh] and no word; a screen reader calls it 'Refresh'.
///
/// From a press until [onRefresh] completes it is busy: it takes no press and
/// no focus, and [OsmlSign.pending] stands in the place of its sign. It keeps
/// its size and its place.
class RefreshButton extends StatefulWidget {
  const RefreshButton({
    super.key,
    this.enabled = true,
    required this.onRefresh,
  });

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Called once for each press. An error ends the busy state as a result does,
  /// and goes to [FlutterError.reportError]; what the user is told of it is for
  /// the page to show.
  final Future<void> Function() onRefresh;

  @override
  State<RefreshButton> createState() => _RefreshButtonState();
}

class _RefreshButtonState extends State<RefreshButton> {
  bool _isBusy = false;

  Future<void> _refresh() async {
    // A second press can come before the frame that shows the first.
    if (_isBusy) return;
    setState(() => _isBusy = true);
    try {
      await widget.onRefresh();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'the design layer',
          context: ErrorDescription('while a page was refreshed'),
        ),
      );
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Pressable(
    enabled: widget.enabled && !_isBusy,
    onTap: _refresh,
    builder: (_, states) => Semantics(
      button: true,
      child: Box(
        color: widget.enabled ? .borderStrong : .border,
        seed: _label.length,
        child: PressedGround(
          isPressed: states.contains(WidgetState.pressed),
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: Sign(
                _isBusy ? .pending : .refresh,
                label: _label,
                ink: widget.enabled ? .text : .textMuted,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
