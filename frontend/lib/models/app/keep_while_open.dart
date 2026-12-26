import 'dart:async';

import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/misc.dart' show KeepAliveLink;
import 'package:riverpod/riverpod.dart';

/// Keeps the auto-disposed provider of [ref] alive for as long as [destination]
/// is open on some tab, also while nothing listens to it. While it is open on
/// none, the provider ends with its last listener. Called in every `build`.
///
/// What other pages watch too, such as the current track, that provider must
/// watch through an auto-disposed provider of its own. While nothing listens,
/// Riverpod holds back what comes through one; a change that comes straight
/// from a shared provider can end the page's provider.
void keepWhileOpen(Ref ref, Destination destination) {
  KeepAliveLink? link;
  // A provider derived from the navigation would be held back too, and the
  // page would never end.
  ref
    ..listen(navigationProvider, (_, navigation) {
      if (navigation.isOpen(destination)) {
        link ??= ref.keepAlive();
      } else {
        link?.close();
        link = null;
      }
    }, fireImmediately: true)
    ..onDispose(() {
      // A change of what the provider watches drops the link, and without a
      // listener no build follows that would take a new one.
      scheduleMicrotask(() {
        if (ref.mounted) keepWhileOpen(ref, destination);
      });
    });
}

/// Keeps the auto-disposed provider of [ref] alive for the whole session, also
/// while nothing listens to it. Called in every `build`; what [keepWhileOpen]
/// says of what the provider watches holds here too.
void keepForSession(Ref ref) {
  ref
    ..keepAlive()
    ..onDispose(() {
      // As in [keepWhileOpen], a change drops the link.
      scheduleMicrotask(() {
        if (ref.mounted) keepForSession(ref);
      });
    });
}
