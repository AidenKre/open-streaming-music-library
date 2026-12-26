import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/ui/library_row.dart';

/// The Manage library page: every track of the library, and those picked to be
/// deleted from the server.
final class ManageLibraryState extends ValueEqual {
  ManageLibraryState({
    required this.sort,
    required this.searchText,
    required this.status,
    required List<ManagedTrackRow> rows,
    required this.moreStatus,
    required Set<String> pickedIds,
    required this.pickedLength,
    required this.pickedBytes,
    required this.deletionText,
    required this.canCheckAgain,
    required this.canReviewDeletion,
  }) : rows = List.unmodifiable(rows),
       pickedIds = Set.unmodifiable(pickedIds);

  /// One of [sorts].
  final LibrarySort sort;

  /// The text the list is searched for; empty when there is no search.
  final String searchText;
  final LoadStatus status;

  /// The rows read so far, in the order of the list.
  final List<ManagedTrackRow> rows;

  /// What stands after the [rows].
  final LoadStatus moreStatus;

  /// By the id of their row, which need not be among [rows].
  final Set<String> pickedIds;

  /// How long all that is picked is together. Null while the length of any of
  /// it is not known.
  final Duration? pickedLength;

  /// How large the files of all that is picked are on the server. Null while
  /// the size of any of them is not known.
  final int? pickedBytes;

  /// Whether the server lets this device delete tracks, in a sentence.
  final String deletionText;

  /// Whether asking the server once more can change [deletionText].
  final bool canCheckAgain;
  final bool canReviewDeletion;

  /// The orders the list offers, as its menu lists them.
  List<LibrarySortOption> get sorts => const [
    titleOption,
    artistOption,
    albumOption,
    yearOption,
    recentlyAddedOption,
  ];

  int get pickedCount => pickedIds.length;

  @override
  List<Object?> get fields => [
    sort,
    searchText,
    status,
    rows,
    moreStatus,
    pickedIds,
    pickedLength,
    pickedBytes,
    deletionText,
    canCheckAgain,
    canReviewDeletion,
  ];
}

/// A track and the size of its file on the server.
final class ManagedTrackRow extends ValueEqual {
  const ManagedTrackRow(this.row, {required this.serverBytes});

  final LibraryTrackRow row;

  /// Null while not known. Never the size of a download.
  final int? serverBytes;

  String get id => row.id;

  @override
  List<Object?> get fields => [row, serverBytes];
}
