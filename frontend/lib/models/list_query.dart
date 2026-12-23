import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// Which items of its kind a library list keeps. An album or artist is kept
/// when one of its tracks is.
enum LibraryFilter {
  all,

  /// What has a usable file on this device (`TrackUI.isDownloaded`).
  downloaded,
}

/// Which rows a library list has and in which order. The page is not part of
/// it, so every page and the count of one list share one query.
final class ListQuery extends ValueEqual {
  /// Throws an [ArgumentError] for an order the list does not have:
  /// [LibrarySort.album] of another kind than tracks, or
  /// [LibrarySort.bestMatch] without a search text.
  const ListQuery({
    required this.kind,
    this.artistId,
    this.sort = LibrarySort.title,
    this.searchText = '',
    this.filter = LibraryFilter.all,
  });

  final MediaKind kind;

  /// Null: of every artist.
  final int? artistId;
  final LibrarySort sort;

  /// As typed; blank keeps every row.
  final String searchText;
  final LibraryFilter filter;

  @override
  List<Object?> get fields => throw UnimplementedError();
}
