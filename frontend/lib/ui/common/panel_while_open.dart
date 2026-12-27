import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:frontend/ui/design/area_route.dart';

/// Opens the panel that [route] makes from [context], for as long as [state]
/// [isOpen]. It closes when the state is no longer open, and then nothing but
/// the panel does. When it is closed in any other way, [onDismissed] is called.
///
/// Nothing opens for a state that is closed. That of a panel that is fading out
/// stays until it has gone, and for the frame after that; a request meanwhile
/// opens nothing.
void openPanelWhile<S>(
  BuildContext context,
  WidgetRef ref, {
  required ProviderListenable<S> state,
  required bool Function(S state) isOpen,
  required AreaRoute<void> Function() route,
  required VoidCallback onDismissed,
}) {
  void open() => _open(
    context,
    ref,
    state: state,
    isOpen: isOpen,
    route: route(),
    onDismissed: onDismissed,
  );
  if (isOpen(ref.read(state))) return open();

  final providers = ProviderScope.containerOf(context, listen: false);
  unawaited(
    providers.pump().then((_) {
      if (context.mounted && isOpen(ref.read(state))) open();
    }),
  );
}

void _open<S>(
  BuildContext context,
  WidgetRef ref, {
  required ProviderListenable<S> state,
  required bool Function(S state) isOpen,
  required AreaRoute<void> route,
  required VoidCallback onDismissed,
}) {
  final shown = ref.listenManual(state, (_, now) {
    // The state may change while the tree is built, when no route may close.
    if (isOpen(now)) return;
    scheduleMicrotask(() {
      if (route.isActive) route.end();
    });
  });
  unawaited(
    route.openFrom(context).then((_) {
      // Closed with the widget of [ref], when the whole app is gone.
      if (shown.closed) return;
      if (isOpen(shown.read())) onDismissed();
      shown.close();
    }),
  );
}
