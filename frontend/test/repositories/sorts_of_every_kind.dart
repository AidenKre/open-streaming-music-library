import 'package:frontend/models/library_sort.dart';

/// The orders any library list may have, with or without a search text.
final sortsOfEveryKind = LibrarySort.values.toSet().difference({
  LibrarySort.album,
  LibrarySort.bestMatch,
});
