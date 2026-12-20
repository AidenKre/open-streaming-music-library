import 'package:flutter/material.dart';

/// Does what a tap on the button inside the widget keyed [key] does. Throws
/// [StateError] when the screen has no such button or it is disabled.
void pressButton(Key key) {
  final keyed = _first(
    WidgetsBinding.instance.rootElement,
    (w) => w.key == key,
  );
  final button = _first(keyed, (w) => w is ButtonStyleButton)?.widget;
  if (button is! ButtonStyleButton || button.onPressed == null) {
    throw StateError('No enabled button at $key');
  }
  button.onPressed!();
}

Element? _first(Element? root, bool Function(Widget widget) matches) {
  if (root == null || matches(root.widget)) return root;
  Element? found;
  root.visitChildren((child) => found ??= _first(child, matches));
  return found;
}
