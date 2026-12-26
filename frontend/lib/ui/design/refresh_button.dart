import 'dart:async';

import 'package:flutter/widgets.dart';

import 'box.dart';
import 'button.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';

const _label = 'Refresh';

/// Reads again what a page shows. A square of 44 pixels in a typed frame, with
/// [OsmlSign.refresh] and no word; a screen reader calls it 'Refresh'.
///
/// From a press until [onRefresh] completes it is busy: it takes no press and
/// no focus, and [OsmlSign.pending] stands in the place of its sign. It keeps
/// its size and its place. All those below one [RefreshScope] are busy
/// together.
class RefreshButton extends StatelessWidget {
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
  Widget build(BuildContext context) => _SharedRefresh.of(context) == null
      ? RefreshScope(child: Builder(builder: _build))
      : _build(context);

  Widget _build(BuildContext context) {
    final _SharedRefresh(:isBusy, :run) = _SharedRefresh.of(context)!;
    return Pressable(
      enabled: enabled && !isBusy,
      onTap: () => run(onRefresh),
      builder: (_, states) => Semantics(
        button: true,
        child: Box(
          color: enabled ? .borderStrong : .border,
          seed: _label.length,
          child: PressedGround(
            isPressed: states.contains(WidgetState.pressed),
            child: SizedBox.fromSize(
              size: Button.leastSize,
              child: Center(
                child: Sign(
                  isBusy ? .pending : .refresh,
                  label: _label,
                  ink: enabled ? .text : .textMuted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Makes every [RefreshButton] in [child] busy while one of them refreshes,
/// also one that comes in the meantime. A button without one above has its own.
class RefreshScope extends StatefulWidget {
  const RefreshScope({super.key, required this.child});

  final Widget child;

  /// Does [refresh] as a press on a [RefreshButton] of the scope around
  /// [context] would: not while they are busy, and they are until it completes.
  /// Without a scope it only calls [refresh].
  static void run(BuildContext context, Future<void> Function() refresh) {
    final shared = context.getInheritedWidgetOfExactType<_SharedRefresh>();
    unawaited(shared == null ? refresh() : shared.run(refresh));
  }

  @override
  State<RefreshScope> createState() => _RefreshScopeState();
}

class _RefreshScopeState extends State<RefreshScope> {
  bool _isBusy = false;

  Future<void> _run(Future<void> Function() refresh) async {
    // A second press can come before the frame that shows the first.
    if (_isBusy) return;
    setState(() => _isBusy = true);
    try {
      await refresh();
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
  Widget build(BuildContext context) =>
      _SharedRefresh(isBusy: _isBusy, run: _run, child: widget.child);
}

class _SharedRefresh extends InheritedWidget {
  const _SharedRefresh({
    required this.isBusy,
    required this.run,
    required super.child,
  });

  final bool isBusy;
  final Future<void> Function(Future<void> Function() refresh) run;

  static _SharedRefresh? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType();

  @override
  bool updateShouldNotify(_SharedRefresh oldWidget) =>
      isBusy != oldWidget.isBusy;
}
