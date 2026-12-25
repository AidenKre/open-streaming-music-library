import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/repositories/browse_repository.dart';

/// A row as `artist:<id>`, `album:<id>` or the track's uuid.
String recentlyAddedKey(RecentlyAddedItem item) => switch (item) {
  RecentlyAddedArtist(:final artist) => 'artist:${artist.id}',
  RecentlyAddedAlbum(:final album) => 'album:${album.id}',
  RecentlyAddedTrack(:final track) => track.uuidId,
};

/// The keys of one page of the recently added [kind], in its order.
Future<List<String>> recentlyAddedKeys(
  BrowseRepository repo,
  MediaKind kind, {
  LibrarySort sort = LibrarySort.dateAdded,
  int? limit,
  int offset = 0,
}) async {
  final rows = await repo
      .watchRecentlyAdded(
        ListQuery(kind: kind, sort: sort),
        limit: limit,
        offset: offset,
      )
      .first;
  return rows.map(recentlyAddedKey).toList();
}
