import 'package:frontend/features/library/viewmodel/library_state.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

const _recentlyAdded = (sort: LibrarySort.dateAdded, label: 'Recently added');
const _recentlyPlayed = (
  sort: LibrarySort.recentlyPlayed,
  label: 'Recently played',
);
const _ofTitledItems = [
  _recentlyAdded,
  (sort: LibrarySort.title, label: 'Title'),
  (sort: LibrarySort.artist, label: 'Artist'),
  (sort: LibrarySort.year, label: 'Year'),
  _recentlyPlayed,
];

extension LibraryTabSorts on MediaKind {
  /// The orders the tab offers, as its menu lists them.
  List<LibrarySortOption> get sorts => switch (this) {
    MediaKind.artists => const [
      (sort: LibrarySort.title, label: 'Name'),
      _recentlyAdded,
      _recentlyPlayed,
    ],
    MediaKind.albums || MediaKind.singles => _ofTitledItems,
    MediaKind.tracks => const [
      ..._ofTitledItems,
      (sort: LibrarySort.album, label: 'Album'),
    ],
  };

  /// The order of the tab until another is chosen.
  LibrarySort get firstSort => switch (this) {
    MediaKind.artists => LibrarySort.title,
    MediaKind.albums || MediaKind.singles => LibrarySort.dateAdded,
    MediaKind.tracks => LibrarySort.album,
  };
}
