import 'package:frontend/features/recently_added/viewmodel/recently_added_sorts.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';

/// A page of what was added lately, as it is opened: on the list of [tab], or
/// on All when that is null, with its Downloaded filter at [downloadedOnly].
typedef RecentlyAddedPageKey = ({MediaKind? tab, bool downloadedOnly});

final class RecentlyAddedState extends ValueEqual {
  const RecentlyAddedState({
    required this.status,
    required this.content,
    required this.moreStatus,
    required this.count,
    required this.isDownloadedOnly,
    required this.alwaysShowsRowMenu,
    required this.canPlay,
    required this.playOffReason,
    required this.isBusy,
    required this.syncLine,
    required this.canRefresh,
  }) : assert(!canPlay || playOffReason == null, 'only what is off has one');

  /// Loading until the first rows of every list of [content] are there, then
  /// ready, whatever a later read or sync brings. An [EmptyStatus] when none of
  /// them has a row: without a message when the library is known to have no
  /// music at all, else with a sentence. An [ErrorStatus] says
  /// `libraryLoadFailedMessage` and can be retried.
  final LoadStatus status;

  final RecentlyAddedContent content;

  /// What stands after the rows: an [ErrorStatus] with
  /// `libraryRowsFailedMessage` after a failed read, a [LoadingStatus] while
  /// more rows of a tab may follow, else a [ReadyStatus].
  final LoadStatus moreStatus;

  /// How many rows the whole list has, with the filter; on All, how many albums
  /// there are. Null while that is not known.
  final int? count;

  /// Whether the Downloaded filter is on.
  final bool isDownloadedOnly;

  /// Whether the '...' of an item does not wait for a pointer over the item.
  final bool alwaysShowsRowMenu;

  /// Whether Play and Shuffle are on.
  final bool canPlay;

  /// Why they are off: only downloads can play now and there are none in what
  /// they would play. Null when they are on, when there is nothing to play
  /// online, and when that is not known yet.
  final String? playOffReason;

  /// Whether a command that plays, queues or downloads is under way.
  final bool isBusy;

  final SyncLine syncLine;
  final bool canRefresh;

  /// How many of the tracks of [album] the page lists, plays and queues. Null
  /// while that is not known.
  int? trackCountOf(LibraryAlbumRow album) =>
      isDownloadedOnly ? album.savedCounts?.saved : album.savedCounts?.total;

  @override
  List<Object?> get fields => [
    status,
    content,
    moreStatus,
    count,
    isDownloadedOnly,
    alwaysShowsRowMenu,
    canPlay,
    playOffReason,
    isBusy,
    syncLine,
    canRefresh,
  ];
}

/// The lists that are shown.
sealed class RecentlyAddedContent extends ValueEqual {
  const RecentlyAddedContent();
}

/// The All tab: the first rows of every kind, the newest first.
final class RecentlyAddedOverview extends RecentlyAddedContent {
  RecentlyAddedOverview({
    required List<RecentlyAddedRow<LibraryArtistRow>> artists,
    required List<RecentlyAddedRow<LibraryAlbumRow>> albums,
    required List<RecentlyAddedRow<LibraryTrackRow>> singles,
    required List<RecentlyAddedRow<LibraryTrackRow>> tracks,
  }) : artists = List.unmodifiable(artists),
       albums = List.unmodifiable(albums),
       singles = List.unmodifiable(singles),
       tracks = List.unmodifiable(tracks);

  final List<RecentlyAddedRow<LibraryArtistRow>> artists;
  final List<RecentlyAddedRow<LibraryAlbumRow>> albums;
  final List<RecentlyAddedRow<LibraryTrackRow>> singles;

  /// The singles too.
  final List<RecentlyAddedRow<LibraryTrackRow>> tracks;

  @override
  List<Object?> get fields => [artists, albums, singles, tracks];
}

/// The list of one kind: a tab of the page, or Home's section.
final class RecentlyAddedList extends RecentlyAddedContent {
  RecentlyAddedList({
    required this.kind,
    required this.sort,
    required List<RecentlyAddedRow<LibraryRow>> rows,
  }) : rows = List.unmodifiable(rows);

  final MediaKind kind;

  /// One of [sorts].
  final LibrarySort sort;

  /// The rows read so far, in the order of the list.
  final List<RecentlyAddedRow<LibraryRow>> rows;

  /// The orders the tab offers, as its menu lists them.
  List<LibrarySortOption> get sorts => kind.recentlyAddedSorts;

  @override
  List<Object?> get fields => [kind, sort, rows];
}

/// A row and when it was added. Of an artist, the library row has no facts.
final class RecentlyAddedRow<R extends LibraryRow> extends ValueEqual {
  const RecentlyAddedRow(this.row, {required this.when});

  final R row;

  /// How long ago it was added, 'last week'; for an artist or album, when its
  /// newest track was.
  final String when;

  /// 'Added last week'.
  String get added => 'Added $when';

  @override
  List<Object?> get fields => [row, when];
}
