import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

const _recentlyPlayed = (
  sort: LibrarySort.recentlyPlayed,
  label: 'Recently played',
);
const _ofTitledItems = [
  recentlyAddedOption,
  titleOption,
  (sort: LibrarySort.artist, label: 'Artist'),
  yearOption,
  _recentlyPlayed,
];

extension LibraryTabSorts on MediaKind {
  /// The orders the tab offers, as its menu lists them.
  List<LibrarySortOption> get sorts => switch (this) {
    MediaKind.artists => const [
      (sort: LibrarySort.title, label: 'Name A–Z'),
      recentlyAddedOption,
      _recentlyPlayed,
    ],
    MediaKind.albums || MediaKind.singles => _ofTitledItems,
    MediaKind.tracks => const [..._ofTitledItems, albumOption],
  };

  /// The order of the tab until another is chosen.
  LibrarySort get firstSort => switch (this) {
    MediaKind.artists => LibrarySort.title,
    MediaKind.albums || MediaKind.singles => LibrarySort.dateAdded,
    MediaKind.tracks => LibrarySort.album,
  };
}
