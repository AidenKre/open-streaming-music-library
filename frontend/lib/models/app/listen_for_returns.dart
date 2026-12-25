import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:riverpod/riverpod.dart';

/// Calls [onReturn] when the page [destination] comes to the front again, and
/// when it is opened once more while it is open, on any tab. The first page to
/// open does not count. Called in every `build`.
void listenForReturns(
  Ref ref,
  Destination destination,
  void Function() onReturn,
) => ref.listen(
  navigationProvider.select(
    (now) => (
      fronts: now.frontCountOf(destination),
      pages: [
        for (final tab in ShellTab.values)
          ...now.stackOf(tab).where((page) => page == destination),
      ].length,
    ),
  ),
  (before, now) {
    final (:fronts, :pages) = before ?? now;
    final isOnOneMore = pages > 0 && now.pages > pages;
    if (now.fronts > fronts || isOnOneMore) onReturn();
  },
);
