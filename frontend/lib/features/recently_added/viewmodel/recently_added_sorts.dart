import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

const _dateAdded = (sort: LibrarySort.dateAdded, label: 'Date added');
const _ofTracks = [_dateAdded, titleOption, artistOption, yearOption];

extension RecentlyAddedSorts on MediaKind {
  /// The orders the tab offers, as its menu lists them. It starts in the first.
  List<LibrarySortOption> get recentlyAddedSorts => switch (this) {
    MediaKind.artists => const [_dateAdded, nameOption],
    MediaKind.albums => const [
      _dateAdded,
      (sort: LibrarySort.title, label: 'Album title'),
      artistOption,
      yearOption,
    ],
    MediaKind.singles || MediaKind.tracks => _ofTracks,
  };
}
