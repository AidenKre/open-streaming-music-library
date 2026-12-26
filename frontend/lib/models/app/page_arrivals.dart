import 'dart:async';

import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

/// Calls [onArrival] each time [page] comes back to the front or is opened once
/// more, on whatever tab. The first time it is opened does not count: what
/// [ref] provides is read for the first time then anyway. Called in every
/// `build`.
void listenForArrivals(Ref ref, Destination page, void Function() onArrival) {
  ({int opened, int inFront}) countsIn(NavigationState navigation) => (
    opened: [
      for (final tab in ShellTab.values)
        ...navigation.stackOf(tab).where((open) => open == page),
    ].length,
    inFront: navigation.frontCountOf(page),
  );

  var before = countsIn(ref.read(navigationProvider));
  var wasEverOpen = before.opened > 0;
  // The counts are kept here, as a listener that was paused hears only of the
  // last change.
  ref.listen(navigationProvider, (_, navigation) {
    final now = countsIn(navigation);
    final isOpenedAgain = wasEverOpen && now.opened > before.opened;
    final hasArrived = isOpenedAgain || now.inFront > before.inFront;
    before = now;
    wasEverOpen = wasEverOpen || now.opened > 0;
    if (hasArrived) onArrival();
  });
  ref.onDispose(() {
    // As in [keepWhileOpen]: a change of what the provider watches ends this
    // listener, and without a listener of its own no build follows that would
    // take a new one before the page comes back.
    scheduleMicrotask(() {
      if (ref.mounted) listenForArrivals(ref, page, onArrival);
    });
  });
}
