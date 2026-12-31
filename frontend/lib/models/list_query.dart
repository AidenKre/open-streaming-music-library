import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';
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
  }) : albumId = null,
       _downloadedOnly = false {
    if (sort == LibrarySort.album && kind != MediaKind.tracks) {
      throw ArgumentError.value(sort, 'sort', 'orders tracks only');
    }
    if (sort == LibrarySort.bestMatch && searchText.trim().isEmpty) {
      throw ArgumentError.value(sort, 'sort', 'needs a search text');
    }
  }

  /// The tracks of [album], in the order of its page.
  ListQuery.album(AlbumScope album, {this.filter = LibraryFilter.all})
    : kind = MediaKind.tracks,
      artistId = album.artistId,
      albumId = album.albumId,
      sort = LibrarySort.album,
      searchText = '',
      _downloadedOnly = false;

  ListQuery._of(
    ListQuery list, {
    LibrarySort? sort,
    LibraryFilter? filter,
    bool? downloadedOnly,
  }) : kind = list.kind,
       artistId = list.artistId,
       albumId = list.albumId,
       sort = sort ?? list.sort,
       searchText = list.searchText,
       filter = filter ?? list.filter,
       _downloadedOnly = downloadedOnly ?? list._downloadedOnly;

  final MediaKind kind;

  /// Null: of every artist.
  final int? artistId;

  /// Null: of every album. Only a list of tracks has one, with its [artistId].
  final int? albumId;
  final LibrarySort sort;

  /// As typed; blank keeps every row.
  final String searchText;
  final LibraryFilter filter;
  final bool _downloadedOnly;

  /// This list by title: the order changes neither how many rows a list has nor
  /// whether it plays, so all its orders share one query for those.
  ListQuery get unordered => ListQuery._of(this, sort: LibrarySort.title);

  /// This list with every row it has when nothing is filtered out.
  ListQuery get unfiltered =>
      ListQuery._of(this, filter: LibraryFilter.all, downloadedOnly: false);

  /// This list narrowed to what is downloaded of it.
  ListQuery get onlyDownloaded => ListQuery._of(this, downloadedOnly: true);

  /// What a track has to pass to be in the list, or to bring its album or
  /// artist into it: every one of these.
  Set<LibraryFilter> get filters => {
    filter,
    if (_downloadedOnly) LibraryFilter.downloaded,
  };

  @override
  List<Object?> get fields => [
    kind,
    artistId,
    albumId,
    sort,
    searchText,
    filter,
    _downloadedOnly,
  ];
}

/// Whether a list has a track, and whether it has one with a usable file on
/// this device.
typedef TracksInList = ({bool any, bool downloaded});
