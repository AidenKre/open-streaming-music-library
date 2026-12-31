import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

extension KeyPress on KeyEvent {
  /// Whether this presses or repeats [key] with no modifier key held.
  bool isPressOf(LogicalKeyboardKey key) =>
      SingleActivator(key).accepts(this, HardwareKeyboard.instance);
}
