import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

/// Calls [onArrival] each time [page] comes back to the front or is opened once
/// more, on whatever tab. The first time it is opened does not count: what
/// [ref] provides is read for the first time then anyway.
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
}
