import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/search_match.dart';
import 'package:frontend/models/ui/library_row.dart';

/// A row that was found, with the letters it was found by. A row found by the
/// name of its album alone has none.
final class SearchRow extends ValueEqual {
  SearchRow(
    this.row, {
    List<LetterRange> nameMatches = const [],
    List<LetterRange> artistMatches = const [],
  }) : nameMatches = List.unmodifiable(nameMatches),
       artistMatches = List.unmodifiable(artistMatches);

  final LibraryRow row;

  /// Places in the title of a track or album, or in the name of an artist.
  final List<LetterRange> nameMatches;

  /// Places in the artist of a track or album; none for the row of an artist.
  final List<LetterRange> artistMatches;

  @override
  List<Object?> get fields => [row, nameMatches, artistMatches];
}

/// What the Search page shows of one kind.
final class SearchSection extends ValueEqual {
  SearchSection({
    required this.kind,
    required List<SearchRow> rows,
    required this.count,
    required this.offersSeeAll,
  }) : rows = List.unmodifiable(rows);

  final MediaKind kind;

  /// The best matches, all of one type: that of the [kind].
  final List<SearchRow> rows;

  /// How many matches there are in all. Null while that is not known.
  final int? count;

  /// Whether there are more matches than the section has room for.
  final bool offersSeeAll;

  @override
  List<Object?> get fields => [kind, rows, count, offersSeeAll];
}

/// The Search page.
final class SearchState extends ValueEqual {
  SearchState({
    required this.searchText,
    required this.isDownloadedOnly,
    required this.status,
    required List<SearchSection> sections,
    required this.moreStatus,
    required this.alwaysShowsRowMenu,
    required this.isBusy,
    required this.syncLine,
    required this.canRefresh,
  }) : sections = List.unmodifiable(sections);

  /// What is searched for, without spaces around it; empty when there is no
  /// search. What is still being typed is not in it.
  final String searchText;

  /// Whether the Downloaded filter is on.
  final bool isDownloadedOnly;

  /// Loading until a first row is there or nothing was found. With a row it is
  /// ready, whatever a later read or sync brings. Without a search it is ready
  /// too, unless there is nothing to search in. Before a whole sync a text
  /// without a match is no result yet: the status then says that the library
  /// has not synced, and is loading while a sync runs. An [ErrorStatus] says
  /// `libraryLoadFailedMessage` and can be retried.
  final LoadStatus status;

  /// One of each kind, also of one without a match: artists, albums, singles,
  /// tracks. None without a search.
  final List<SearchSection> sections;

  /// An [ErrorStatus] with `libraryRowsFailedMessage` when a read failed beside
  /// rows that are shown, else a [ReadyStatus].
  final LoadStatus moreStatus;

  /// Whether the '...' of a row does not wait for a pointer over the row.
  final bool alwaysShowsRowMenu;

  /// Whether a command that plays, queues or downloads is under way.
  final bool isBusy;

  final SyncLine syncLine;
  final bool canRefresh;

  @override
  List<Object?> get fields => [
    searchText,
    isDownloadedOnly,
    status,
    sections,
    moreStatus,
    alwaysShowsRowMenu,
    isBusy,
    syncLine,
    canRefresh,
  ];
}

/// All matches of one kind, on a page of their own.
final class SearchSeeAllState extends ValueEqual {
  SearchSeeAllState({
    required this.kind,
    required this.searchText,
    required this.isDownloadedOnly,
    required this.count,
    required this.status,
    required List<SearchRow> rows,
    required this.moreStatus,
    required this.alwaysShowsRowMenu,
    required this.canPlay,
    required this.playOffReason,
    required this.isBusy,
    required this.syncLine,
    required this.canRefresh,
  }) : assert(!canPlay || playOffReason == null, 'only what is off has one'),
       rows = List.unmodifiable(rows);

  final MediaKind kind;
  final String searchText;

  /// Whether the page's own Downloaded filter is on.
  final bool isDownloadedOnly;

  /// How many matches there are in all. Null while that is not known.
  final int? count;

  /// As that of [SearchState].
  final LoadStatus status;

  /// The matches read so far, the best first.
  final List<SearchRow> rows;

  /// What stands after [rows]: a [LoadingStatus] while more may follow, an
  /// [ErrorStatus] with `libraryRowsFailedMessage` after a failed read, else a
  /// [ReadyStatus].
  final LoadStatus moreStatus;

  /// Whether the '...' of a row does not wait for a pointer over the row.
  final bool alwaysShowsRowMenu;

  /// Whether Play and Shuffle are on for the whole list.
  final bool canPlay;

  /// Why they are off: only downloads can play now and the list has none. Null
  /// when they are on, and when it is not known yet whether anything can play.
  final String? playOffReason;

  /// Whether a command that plays, queues or downloads is under way.
  final bool isBusy;

  final SyncLine syncLine;
  final bool canRefresh;

  @override
  List<Object?> get fields => [
    kind,
    searchText,
    isDownloadedOnly,
    count,
    status,
    rows,
    moreStatus,
    alwaysShowsRowMenu,
    canPlay,
    playOffReason,
    isBusy,
    syncLine,
    canRefresh,
  ];
}
