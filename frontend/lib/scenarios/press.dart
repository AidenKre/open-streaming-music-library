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
  final button = _first(keyed, (w) => w is Pressable || w is ButtonStyleButton);
  final press = switch (button?.widget) {
    Pressable(enabled: true, :final onTap) => onTap,
    ButtonStyleButton(:final onPressed) => onPressed,
    _ => null,
  };
  if (press == null) throw StateError('No enabled button at $key');
  press();
}

Element? _first(Element? root, bool Function(Widget widget) matches) {
  if (root == null || matches(root.widget)) return root;
  Element? found;
  root.visitChildren((child) => found ??= _first(child, matches));
  return found;
}
