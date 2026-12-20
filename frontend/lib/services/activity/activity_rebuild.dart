import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Rebuilds the provider behind [ref] whenever [source] changes, for the
/// managers that publish through a listenable rather than a provider.
void rebuildOnChange(Ref ref, Listenable source) {
  void onChange() => ref.invalidateSelf();
  source.addListener(onChange);
  ref.onDispose(() => source.removeListener(onChange));
}
