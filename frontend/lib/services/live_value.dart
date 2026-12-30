import 'package:flutter/foundation.dart';
import 'package:riverpod/riverpod.dart';

/// [listenable]'s value; the provider of [ref] is built again whenever it
/// changes.
T liveValue<T>(Ref ref, ValueListenable<T> listenable) {
  void onChange() => ref.invalidateSelf();
  listenable.addListener(onChange);
  ref.onDispose(() => listenable.removeListener(onChange));
  return listenable.value;
}
