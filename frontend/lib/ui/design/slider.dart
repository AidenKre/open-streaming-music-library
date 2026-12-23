import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'focus_ring.dart';
import 'line_look.dart';
import 'osml_theme.dart';
import 'printed_line.dart';
import 'tokens.dart';
import 'touch_target.dart';

const _stepKeys = {
  SingleActivator(LogicalKeyboardKey.arrowRight): _StepIntent(1),
  SingleActivator(LogicalKeyboardKey.arrowUp): _StepIntent(1),
  SingleActivator(LogicalKeyboardKey.arrowLeft): _StepIntent(-1),
  SingleActivator(LogicalKeyboardKey.arrowDown): _StepIntent(-1),
};

/// A swipe on a trackpad scrolls and never sets a value.
final _settingDevices = {...PointerDeviceKind.values}
  ..remove(PointerDeviceKind.trackpad);

/// Sets a value on a line by hand: a [LineLook] line with a tilted handle at
/// [value]. The line looks as that of a progress bar, also while the value is
/// unknown; then there is no handle.
///
/// It shows what [value] says and only reports. The one exception is a drag:
/// until it ends the handle is under the finger that began it, whatever [value]
/// becomes and whatever other fingers do. A finger or a trackpad swipe that
/// scrolls the page moves nothing.
///
/// The line is as wide as the room it is given, in the middle of a
/// [TouchTarget]. At the ends the handle reaches a few pixels past the box. The
/// handle is in the text colour, while it is dragged in that of a press. A
/// disabled slider is printed in the muted text colour. The focus shows as the
/// ring of a pressable.
///
/// With the focus on it, the right and up arrow keys add a [step] and the left
/// and down ones take one off, on and on while the key is held. The focus stays
/// on it at both ends and while the value is unknown.
///
/// A screen reader finds a slider named [label], hears the value it shows in
/// the words of [valueInWords], and moves it by a [step].
class Slider extends StatefulWidget {
  const Slider({
    super.key,
    required this.label,
    required this.value,
    required this.valueInWords,
    required this.step,
    this.look = LineLook.thin,
    this.enabled = true,
    required this.onChanging,
    required this.onChanged,
    required this.onCancelled,
  });

  /// What it sets: 'Position'. It is spoken and not drawn.
  final String label;

  /// The part of the line before the handle, from 0 to 1. While it is null, for
  /// unknown, no new input is taken and no value is spoken.
  final double? value;

  /// A value from 0 to 1 as it is spoken: '1:48 of 4:12'.
  final String Function(double value) valueInWords;

  /// How far one key press moves it, as a part of the line.
  final double step;

  final LineLook look;

  /// Whether it can be moved. One that cannot takes no press and no focus; a
  /// drag that is going on ends without a report.
  final bool enabled;

  /// Called with each value on the way while it is dragged.
  final ValueChanged<double> onChanging;

  /// Called once with the new value: when a drag is let go, for a tap on the
  /// line, and for each step. A step at the end of the line reports nothing.
  final ValueChanged<double> onChanged;

  /// Called in place of [onChanged] when the system takes a drag away, with
  /// the value from before the drag, for a caller that followed [onChanging].
  final ValueChanged<double> onCancelled;

  @override
  State<Slider> createState() => _SliderState();
}

class _StepIntent extends Intent {
  const _StepIntent(this.steps);

  /// 1 to the right, -1 to the left.
  final int steps;
}

class _SliderState extends State<Slider> {
  /// Where the handle is while it is dragged, and the value from before.
  ({double handle, double before})? _drag;

  /// Whether the finger that is down may move it. One that was down while it
  /// was disabled may not, also once it is enabled again.
  bool _followsFinger = false;

  /// The pointer that drags it, or may begin to.
  int? _dragPointer;

  bool _showsFocus = false;

  late final _actions = <Type, Action<Intent>>{
    _StepIntent: CallbackAction<_StepIntent>(
      onInvoke: (intent) => _moveBy(intent.steps),
    ),
  };

  /// The value that is drawn and spoken.
  double? get _shown => _drag?.handle ?? widget.value?.clamp(0.0, 1.0);

  /// Whether a new press, key or drag may move it.
  bool get _takesInput =>
      widget.enabled && widget.value != null && _drag == null;

  @override
  void didUpdateWidget(Slider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _drag = null;
      _followsFinger = false;
    }
  }

  @override
  void dispose() {
    // The pointer may still be cancelled after this.
    _drag = null;
    super.dispose();
  }

  double _valueAt(Offset position) =>
      (position.dx / context.size!.width).clamp(0.0, 1.0);

  double _stepped(double value, int steps) =>
      (value + steps * widget.step).clamp(0.0, 1.0);

  void _moveBy(int steps) {
    if (!_takesInput) return;
    final value = _shown!;
    final next = _stepped(value, steps);
    if (next != value) widget.onChanged(next);
  }

  void _tapped(TapUpDetails details) {
    if (_takesInput && _followsFinger) {
      widget.onChanged(_valueAt(details.localPosition));
    }
  }

  void _dragStarted(DragStartDetails details) {
    if (_takesInput && _followsFinger) {
      _dragTo(details.localPosition, before: widget.value!);
    }
  }

  void _dragMoved(DragUpdateDetails details) {
    if (_drag case (handle: _, :final before)) {
      _dragTo(details.localPosition, before: before);
    }
  }

  void _dragTo(Offset position, {required double before}) {
    final value = _valueAt(position);
    setState(() => _drag = (handle: value, before: before));
    widget.onChanging(value);
  }

  void _dragEnded(DragEndDetails _) {
    if (_drag case (:final handle, before: _)) {
      setState(() => _drag = null);
      widget.onChanged(handle);
    }
  }

  /// Runs before the recognizer, which reports a cancelled drag as an ended
  /// one.
  void _pointerCancelled(PointerCancelEvent event) {
    if (event.pointer != _dragPointer) return;
    if (_drag case (handle: _, :final before)) {
      setState(() => _drag = null);
      widget.onCancelled(before);
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final canStep = _takesInput;
    String? inWords(double? value) =>
        value == null ? null : widget.valueInWords(value);

    return Semantics(
      container: true,
      slider: true,
      enabled: widget.enabled,
      label: widget.label,
      value: inWords(shown),
      increasedValue: canStep ? inWords(_stepped(shown!, 1)) : null,
      decreasedValue: canStep ? inWords(_stepped(shown!, -1)) : null,
      onIncrease: canStep ? () => _moveBy(1) : null,
      onDecrease: canStep ? () => _moveBy(-1) : null,
      child: FocusableActionDetector(
        enabled: widget.enabled,
        shortcuts: _stepKeys,
        actions: _actions,
        mouseCursor: widget.enabled && widget.value != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (shows) => setState(() => _showsFocus = shows),
        child: Listener(
          onPointerDown: (_) =>
              _followsFinger = widget.enabled && _drag == null,
          onPointerCancel: _pointerCancelled,
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            gestures: _gesturesFor(MediaQuery.maybeGestureSettingsOf(context)),
            child: _buildTarget(context, shown),
          ),
        ),
      ),
    );
  }

  Map<Type, GestureRecognizerFactory> _gesturesFor(
    DeviceGestureSettings? settings,
  ) => {
    TapGestureRecognizer:
        GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
          () => TapGestureRecognizer(supportedDevices: _settingDevices),
          (recognizer) => recognizer
            ..gestureSettings = settings
            ..onTapUp = _tapped,
        ),
    _OnePointerDragRecognizer:
        GestureRecognizerFactoryWithHandlers<_OnePointerDragRecognizer>(
          () => _OnePointerDragRecognizer(
            supportedDevices: _settingDevices,
            onPointerTaken: (pointer) => _dragPointer = pointer,
          ),
          (recognizer) => recognizer
            ..gestureSettings = settings
            ..onStart = _dragStarted
            ..onUpdate = _dragMoved
            ..onEnd = _dragEnded,
        ),
  };

  Widget _buildTarget(BuildContext context, double? shown) {
    final OsmlColor handle;
    if (!widget.enabled) {
      handle = .textMuted;
    } else {
      handle = _drag == null ? .text : .tap;
    }

    return FocusRing(
      isShown: _showsFocus,
      child: TouchTarget(
        child: PrintedLine(
          value: shown,
          look: widget.look,
          handleInk: context.osml.color(handle),
          isMuted: !widget.enabled,
        ),
      ),
    );
  }
}

/// Follows the first pointer that comes down, and no other until that one is
/// gone.
class _OnePointerDragRecognizer extends HorizontalDragGestureRecognizer {
  _OnePointerDragRecognizer({
    required super.supportedDevices,
    required this.onPointerTaken,
  });

  final ValueChanged<int> onPointerTaken;

  int? _pointer;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      _pointer == null && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _pointer = event.pointer;
    onPointerTaken(event.pointer);
    super.addAllowedPointer(event);
  }

  /// The inherited one would give up the pointer it has.
  @override
  void handleNonAllowedPointer(PointerDownEvent event) {}

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointer = null;
    super.didStopTrackingLastPointer(pointer);
  }
}
