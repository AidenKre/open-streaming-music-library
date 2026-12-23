import 'package:flutter/material.dart';
import 'package:frontend/ui/design/pressable.dart';

/// Does what a tap does on the first button at or inside the widget keyed
/// [key]: one of the design layer, which is any [Pressable], or one of
/// Material's. Throws [StateError], naming [key], when the screen has no such
/// button or it is disabled.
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
