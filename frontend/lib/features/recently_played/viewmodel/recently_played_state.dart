import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';

/// Shown in place of a list without rows.
const noRecentlyPlayedMessage = 'No recently played items';

/// Shown in place of [noRecentlyPlayedMessage] with the Downloaded filter on.
const noDownloadedRecentsMessage = 'No downloaded recents';

/// Shown when a list could not be read and has no rows to show.
const recentlyPlayedLoadFailedMessage = "Couldn't load recently played.";

/// Shown after the rows of a full list when the rows after them could not be
/// read.
const recentlyPlayedRowsFailedMessage =
    "Couldn't load more of recently played.";

/// Shown once above the rows of a page when any of them could not be renewed,
/// below the heading of a section on a page of something else, and also where
/// further rows of a full list would follow.
const recentlyPlayedUpdateFailedMessage = "Couldn't update recently played.";

final class RecentlyPlayedState extends ValueEqual {
  RecentlyPlayedState({
    required this.isDownloadedOnly,
    required List<PlayedList> lists,
    required this.alwaysShowsRowMenu,
    required this.canPlay,
    required this.playOffReason,
    required this.isBusy,
    required this.syncLine,
    required this.canRefresh,
  }) : assert(!canPlay || playOffReason == null, 'only what is off has one'),
       lists = List.unmodifiable(lists);

  /// Whether the Downloaded filter is on.
  final bool isDownloadedOnly;

  /// One for each kind of the place, from the top, also while it has no rows.
  final List<PlayedList> lists;

  /// Whether the '...' of a row always stands there; otherwise it waits for a
  /// pointer or the keyboard focus.
  final bool alwaysShowsRowMenu;

  /// Whether Play and Shuffle are on, for all [lists] together. Always false
  /// for a section, which has neither.
  final bool canPlay;

  /// Why they are off: only downloads can play now and the lists have none.
  /// Null when they are on, when there is nothing to play online either, when
  /// that is not known yet, and for a section.
  final String? playOffReason;

  /// Whether a command that plays or queues is under way.
  final bool isBusy;

  final SyncLine syncLine;

  /// False offline.
  final bool canRefresh;

  /// That of [lists] as one: ready once any of them has rows. Else loading
  /// while one is, an [ErrorStatus] when one could not be read, and an
  /// [EmptyStatus] when all are empty.
  LoadStatus get status {
    final all = [for (final list in lists) list.status];
    return all.whereType<ReadyStatus>().firstOrNull ??
        all.whereType<LoadingStatus>().firstOrNull ??
        all.whereType<ErrorStatus>().firstOrNull ??
        all.first;
  }

  /// What the place shows from its top. When it changes, the place goes to its
  /// top: with another filter, and not with a new snapshot.
  Object get listValue => isDownloadedOnly;

  @override
  List<Object?> get fields => [
    isDownloadedOnly,
    lists,
    alwaysShowsRowMenu,
    canPlay,
    playOffReason,
    isBusy,
    syncLine,
    canRefresh,
  ];
}

/// What was played of one kind, the last played first. The order and the set
/// are those of a snapshot, so a later play moves nothing.
final class PlayedList extends ValueEqual {
  PlayedList({
    required this.kind,
    required this.status,
    required List<PlayedRow> rows,
    required this.failedUpdate,
    required this.moreStatus,
  }) : rows = List.unmodifiable(rows);

  final MediaKind kind;

  /// Loading until the first rows are there, and again after a change of the
  /// filter, but not while another snapshot is taken. An [EmptyStatus] says
  /// [noRecentlyPlayedMessage] or [noDownloadedRecentsMessage]. An
  /// [ErrorStatus] says [recentlyPlayedLoadFailedMessage] and can be retried.
  final LoadStatus status;

  /// The rows read so far. On the page of short sections no more than its
  /// section has at most.
  final List<PlayedRow> rows;

  /// Why [rows] could not be renewed, to be shown above them: it says
  /// [recentlyPlayedUpdateFailedMessage]. Null when that did not fail.
  final ErrorStatus? failedUpdate;

  /// What stands after [rows]: a [LoadingStatus] while more may follow, an
  /// [ErrorStatus] after a failed read, else a [ReadyStatus]. A short section
  /// that has all its rows is ready. The error says
  /// [recentlyPlayedRowsFailedMessage] when those after [rows] could not be
  /// read. In a full list with more to read, it is [failedUpdate] while there
  /// is one: nothing more is read until it was tried again.
  final LoadStatus moreStatus;

  @override
  List<Object?> get fields => [kind, status, rows, failedUpdate, moreStatus];
}

/// A row that keeps following its track, album or artist.
final class PlayedRow extends ValueEqual {
  const PlayedRow(this.item, {required this.detail});

  /// Its `facts` are null for an artist.
  final LibraryRow item;

  /// What the row says of the plays. For a track 'Playing' while it is the
  /// current one, else when it was last played: the clock time today, 'last
  /// month' for a play from then; it changes at midnight. For an artist how
  /// often they were played, as '9 plays', and null at none. Null for an album,
  /// and for what is not known.
  final String? detail;

  @override
  List<Object?> get fields => [item, detail];
}
