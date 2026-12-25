import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The Library page: LIBRARY with its four tabs, what searches, orders and
/// narrows the shown one, and the list of that.
///
/// The head scrolls away with the list. On compact its first line has Shuffle
/// library and Settings, and its last one how much the shown list holds. On a
/// wide layout the numbers of all four lists stand below the tabs. The refresh
/// button stands left of Select, which is off: nothing can be selected here.
///
/// Play and Shuffle for the whole shown list stand first in the body, while the
/// list loads and while it has rows. A screen reader hears what they are for:
/// 'Play albums' and 'Shuffle albums'. The line of the sync follows, and then
/// the rows, or what the state says in their place. The rows of artists and
/// albums are drawn; the tabs Singles and Tracks have no rows.
///
/// Another tab, order, search text or filter shows the page from its top.
class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}
