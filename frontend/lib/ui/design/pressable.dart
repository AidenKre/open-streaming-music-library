import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

const _minTarget = 48.0;
const _ringWidth = 2.0;

const _tapKeys = [
  SingleActivator(LogicalKeyboardKey.enter),
  SingleActivator(LogicalKeyboardKey.numpadEnter),
  SingleActivator(LogicalKeyboardKey.space),
];
const _menuKeys = [
  SingleActivator(LogicalKeyboardKey.contextMenu),
  SingleActivator(LogicalKeyboardKey.f10, shift: true),
];

/// Reports what a user does to one part of the screen, each kind of input on
/// its own, and gives the states it is in to [builder], which draws it.
///
/// The target is as large as the drawing, and at least 48 pixels on each side
/// where its parent leaves the room. A smaller drawing stands in its middle at
/// its own size: it gets the constraints of the parent unchanged.
///
/// The states are, of [WidgetState]:
///
/// - `hovered` while a mouse is over it, also when the last input was a touch;
/// - `focused` while the keyboard focus is on it or on a part inside it. After
///   a touch the focus is not shown until a key is used;
/// - `pressed` while a press may still become a tap;
/// - `disabled`, then the only one.
///
/// Its only look is the focus ring, a line of [OsmlColor.firstInk] along the
/// inner edge of the target, which moves nothing. It shows while the focus is
/// shown and is on this target itself.
///
/// In one that stands inside another, the inner one takes the input it has a
/// callback for, and the outer one gets the rest. A disabled inner one takes
/// the same presses and reports none of them: a tap on a disabled button in a
/// row is not a tap on the row.
///
/// A screen reader finds each one as an item of its own, so a role or a label
/// for it is set inside [builder], not around the [Pressable].
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    this.enabled = true,
    required this.onTap,
    this.onLongPress,
    this.onRightClick,
    required this.builder,
  });

  /// Whether it takes input. One that is not takes no focus and reports
  /// nothing, not even a press during which it was enabled or disabled.
  final bool enabled;

  /// Called for a tap, and for Enter and Space, once however long the key is
  /// held. A press ends, for good and without a report, as soon as the pointer
  /// is outside the target.
  final VoidCallback onTap;

  /// Called while the finger is still down; no tap follows. Without it a long
  /// press is a tap.
  final VoidCallback? onLongPress;

  /// Called for a right-click, and for the menu key and Shift+F10.
  final VoidCallback? onRightClick;

  final Widget Function(BuildContext context, Set<WidgetState> states) builder;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  @override
  void didUpdateWidget(Pressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A disabled recognizer does not report that its press has ended.
    if (!widget.enabled) _pressed = false;
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    super.dispose();
  }

  void _highlightModeChanged(FocusHighlightMode _) => setState(() {});

  void _setHovered(bool hovered) => setState(() => _hovered = hovered);

  bool _isOnTarget(Offset position) => context.size!.contains(position);

  void _setPressed(bool pressed) {
    if (pressed != _pressed) setState(() => _pressed = pressed);
  }

  KeyEventResult _keyPressed(FocusNode node, KeyEvent event) {
    bool isOneOf(List<SingleActivator> keys) =>
        keys.any((key) => key.accepts(event, HardwareKeyboard.instance));

    final VoidCallback? report;
    if (!widget.enabled) {
      report = null;
    } else if (isOneOf(_tapKeys)) {
      // A part inside that leaves these keys alone, such as a text field, is
      // not a tap on this one.
      report = node.hasPrimaryFocus ? widget.onTap : null;
    } else {
      report = isOneOf(_menuKeys) ? widget.onRightClick : null;
    }
    if (report == null) return KeyEventResult.ignored;

    if (event is KeyDownEvent) report();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    enabled: widget.enabled,
    onTap: widget.enabled ? widget.onTap : null,
    onLongPress: widget.enabled ? widget.onLongPress : null,
    child: MouseRegion(
      cursor: widget.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: RawGestureDetector(
        gestures: _gestures,
        child: Focus(
          canRequestFocus: widget.enabled,
          onKeyEvent: _keyPressed,
          child: Builder(builder: _buildTarget),
        ),
      ),
    ),
  );

  Map<Type, GestureRecognizerFactory> get _gestures => {
    _TargetTapRecognizer:
        GestureRecognizerFactoryWithHandlers<_TargetTapRecognizer>(
          _TargetTapRecognizer.new,
          (recognizer) => recognizer
            ..enabled = widget.enabled
            ..isOnTarget = _isOnTarget
            ..onTapDown = ((_) => _setPressed(true))
            ..onTapUp = ((_) => _setPressed(false))
            ..onTapCancel = (() => _setPressed(false))
            ..onTap = widget.onTap
            ..onSecondaryTap = widget.onRightClick,
        ),
    if (widget.onLongPress != null)
      _TargetLongPressRecognizer:
          GestureRecognizerFactoryWithHandlers<_TargetLongPressRecognizer>(
            _TargetLongPressRecognizer.new,
            (recognizer) => recognizer
              ..enabled = widget.enabled
              ..isOnTarget = _isOnTarget
              ..onLongPress = widget.onLongPress,
          ),
  };

  /// [context] is below the [Focus], so this runs again when the focus moves.
  Widget _buildTarget(BuildContext context) {
    final focus = Focus.of(context);
    final showsFocus =
        widget.enabled &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final states = {
      if (!widget.enabled)
        WidgetState.disabled
      else ...{
        if (_hovered) WidgetState.hovered,
        if (showsFocus && focus.hasFocus) WidgetState.focused,
        if (_pressed) WidgetState.pressed,
      },
    };

    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: showsFocus && focus.hasPrimaryFocus
            ? Border.all(
                color: context.osml.color(.firstInk),
                width: _ringWidth,
              )
            : null,
      ),
      child: Stack(
        alignment: Alignment.center,
        fit: StackFit.passthrough,
        children: [
          const SizedBox.square(dimension: _minTarget),
          widget.builder(context, states),
        ],
      ),
    );
  }
}

class _TargetTapRecognizer extends TapGestureRecognizer with _TargetPress {}

class _TargetLongPressRecognizer extends LongPressGestureRecognizer
    with _TargetPress {}

/// Leaves a press alone that a recognizer of the same class further inside has
/// taken. Without this the outer part would be drawn as pressed too, and would
/// report the press when the inner one drops it.
mixin _TargetPress on PrimaryPointerGestureRecognizer {
  /// The last press each class took, as it was before any transform. A press
  /// reaches the innermost part first.
  static final _taken = <Type, PointerEvent>{};

  late bool Function(Offset position) isOnTarget;

  bool _enabled = true;

  /// While false, presses are taken and not reported. A change drops the press
  /// that is going on.
  set enabled(bool enabled) {
    if (enabled == _enabled) return;
    _enabled = enabled;
    if (state == GestureRecognizerState.possible) _drop();
  }

  void _drop() {
    resolve(GestureDisposition.rejected);
    stopTrackingPointer(primaryPointer!);
  }

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      !identical(event.original ?? event, _taken[runtimeType]) &&
      super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _taken[runtimeType] = event.original ?? event;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (state == GestureRecognizerState.possible &&
        event.pointer == primaryPointer &&
        !isOnTarget(event.localPosition)) {
      _drop();
    } else {
      super.handleEvent(event);
    }
  }

  @override
  T? invokeCallback<T>(
    String name,
    RecognizerCallback<T> callback, {
    String Function()? debugReport,
  }) => _enabled
      ? super.invokeCallback(name, callback, debugReport: debugReport)
      : null;
}
