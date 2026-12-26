import 'package:frontend/features/library/viewmodel/library_mode.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/picked_items.dart';
import 'package:frontend/models/ui/library_row.dart';

final class LibraryState extends ValueEqual {
  LibraryState({
    required this.tab,
    required List<LibrarySortOption> sorts,
    required this.sort,
    required this.searchText,
    required this.filter,
    required Map<MediaKind, int> counts,
    required this.status,
    required List<LibraryRow> rows,
    required this.moreStatus,
    required this.alwaysShowsRowMenu,
    required this.canPlay,
    required this.playOffReason,
    required this.isBusy,
    required this.shuffleLibrary,
    required this.syncLine,
    required this.canRefresh,
    required this.mode,
    required Set<String> selectedIds,
    required this.picked,
    required this.deleteDownloadsLabel,
    required this.offersPickAction,
    required this.pickedSize,
    required Map<String, String> badges,
    required Set<String> onDeviceIds,
    required this.openings,
  }) : assert(!canPlay || playOffReason == null, 'only what is off has one'),
       sorts = List.unmodifiable(sorts),
       counts = Map.unmodifiable(counts),
       rows = List.unmodifiable(rows),
       selectedIds = Set.unmodifiable(selectedIds),
       badges = Map.unmodifiable(badges),
       onDeviceIds = Set.unmodifiable(onDeviceIds);

  /// The tab that is shown. All of [sorts], [sort], [status], [rows],
  /// [moreStatus] and [canPlay] are about its list.
  final MediaKind tab;

  /// The orders the tab offers, as its menu lists them.
  final List<LibrarySortOption> sorts;

  /// The order of the tab: one of [sorts].
  final LibrarySort sort;

  /// What every tab is searched for, without spaces around it; empty when there
  /// is no search. What is still being typed is not in it.
  final String searchText;

  /// What the lists keep: that of the [mode] in a pick, else what the
  /// Downloaded filter says.
  final LibraryFilter filter;

  /// Whether the Downloaded filter is on, which a [PickMode] does not have.
  bool get isDownloadedOnly => filter == LibraryFilter.downloaded;

  /// How many rows the whole list of each tab has, with [searchText] and the
  /// filter. A tab whose number is not known is not in it.
  final Map<MediaKind, int> counts;

  /// Loading until the first rows of the list are there, then ready, whatever a
  /// later read or sync brings. An [EmptyStatus] when the list was read and has
  /// no row, with a message when that is for the search text or because the
  /// library has not synced yet. An [ErrorStatus] says
  /// `libraryLoadFailedMessage` and can be retried.
  final LoadStatus status;

  /// The rows read so far, in the order of the list: of one type, that of the
  /// [tab].
  final List<LibraryRow> rows;

  /// What stands after [rows]: a [LoadingStatus] while more may follow, an
  /// [ErrorStatus] with `libraryRowsFailedMessage` after a failed read, else a
  /// [ReadyStatus].
  final LoadStatus moreStatus;

  /// Whether the '...' of a row does not wait for a pointer over the row.
  final bool alwaysShowsRowMenu;

  /// Whether Play and Shuffle are on for the whole list.
  final bool canPlay;

  /// Why they are off: only downloads can play now and the list has none. Null
  /// when they are on, when the list has no tracks online, and when it is not
  /// known yet whether anything can play.
  final String? playOffReason;

  /// Whether a command that plays, queues, downloads, converts or deletes is
  /// under way, also while a quality for a download is asked for.
  final bool isBusy;

  /// The button for the whole library, whatever the page shows. Null while the
  /// library on this device has no tracks, or has not been read.
  final LibraryShuffle? shuffleLibrary;

  final SyncLine syncLine;
  final bool canRefresh;

  final LibraryMode mode;

  /// The ids of the picked rows of the [tab], also of those not in [rows].
  final Set<String> selectedIds;

  /// What is picked on all tabs together, also what the search text or the
  /// filter hides.
  final PickedItems picked;

  /// The button that deletes the finished downloads of what is picked. Null
  /// without the Downloaded filter, without such a download, and while their
  /// number is not known.
  final String? deleteDownloadsLabel;

  /// Whether what a [PickMode] picks for can be started now. False in another
  /// mode.
  final bool offersPickAction;

  /// How much the picks of a [PickMode] are: '320 MB' of files on the server,
  /// or 'about 86 MB' for a download that the server converts. A download
  /// counts only the tracks that are not on this device. Null without a picked
  /// track that counts, while they are read, and when it is not known for one
  /// of them.
  final String? pickedSize;

  /// What the covers of albums say in a [PickMode], by the id of the row: 'On
  /// device' or '4 of 11' for a download, 'FLAC · 320 MB' for a conversion. A
  /// row that has nothing to say is not in it.
  final Map<String, String> badges;

  /// The ids of the [rows] that cannot be picked for a download, as their track
  /// is on this device already. Empty in another mode.
  final Set<String> onDeviceIds;

  /// How often the page was opened with `LibraryCommands.openWith`.
  final int openings;

  /// What the page shows from its top. When it changes, the page goes there.
  Object get listValue => (tab, sort, searchText, filter, openings);

  @override
  List<Object?> get fields => [
    tab,
    sorts,
    sort,
    searchText,
    filter,
    counts,
    status,
    rows,
    moreStatus,
    alwaysShowsRowMenu,
    canPlay,
    playOffReason,
    isBusy,
    shuffleLibrary,
    syncLine,
    canRefresh,
    mode,
    selectedIds,
    picked,
    deleteDownloadsLabel,
    offersPickAction,
    pickedSize,
    badges,
    onDeviceIds,
    openings,
  ];
}
