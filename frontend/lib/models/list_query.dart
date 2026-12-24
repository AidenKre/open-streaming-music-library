import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

/// Which items of its kind a library list keeps. An album or artist is kept
/// when one of its tracks is.
enum LibraryFilter {
  all,

  /// What has a usable file on this device (`TrackUI.isDownloaded`).
  downloaded,

  /// What has no usable file on this device: a damaged download too.
  notOnDevice,

  /// What is FLAC on the server, whatever a download was converted to.
  flacOnly;

  /// [downloaded] when [downloadedOnly], else [all].
  static LibraryFilter ofDownloadedOnly(bool downloadedOnly) =>
      downloadedOnly ? downloaded : all;
}

/// Which rows a library list has and in which order. The page is not part of
/// it, so every page and the count of one list share one query.
final class ListQuery extends ValueEqual {
  /// Throws an [ArgumentError] for an order the list does not have:
  /// [LibrarySort.album] of another kind than tracks, or
  /// [LibrarySort.bestMatch] without a search text.
  ListQuery({
    required this.kind,
    this.artistId,
    this.sort = LibrarySort.title,
    this.searchText = '',
    this.filter = LibraryFilter.all,
  }) {
    if (sort == LibrarySort.album && kind != MediaKind.tracks) {
      throw ArgumentError.value(sort, 'sort', 'orders tracks only');
    }
    if (sort == LibrarySort.bestMatch && searchText.trim().isEmpty) {
      throw ArgumentError.value(sort, 'sort', 'needs a search text');
    }
  }

  final MediaKind kind;

  /// Null: of every artist.
  final int? artistId;
  final LibrarySort sort;

  /// As typed; blank keeps every row.
  final String searchText;
  final LibraryFilter filter;

  /// The same list with only what is downloaded, in place of its [filter].
  ListQuery get onlyDownloaded => ListQuery(
    kind: kind,
    artistId: artistId,
    sort: sort,
    searchText: searchText,
    filter: LibraryFilter.downloaded,
  );

  @override
  List<Object?> get fields => [kind, artistId, sort, searchText, filter];
}

/// Whether a list has a track, and whether it has one with a usable file on
/// this device.
typedef TracksInList = ({bool any, bool downloaded});
