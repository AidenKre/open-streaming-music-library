import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';

/// The Deletions page. A deletion is a row of one of its two parts, never of
/// both.
final class DeletionsState extends ValueEqual {
  DeletionsState({
    required this.status,
    required List<DeletionRow> unfinished,
    required List<DeletionRow> receipts,
    required this.moreStatus,
    required this.hasMore,
  }) : unfinished = List.unmodifiable(unfinished),
       receipts = List.unmodifiable(receipts);

  /// Ready as soon as either part has a row.
  final LoadStatus status;

  /// The first part: under way, refused, of an unknown result, or finished and
  /// not among the [receipts] yet.
  final List<DeletionRow> unfinished;

  /// The second part, the newest first.
  final List<DeletionRow> receipts;

  /// What stands after the [receipts] while [status] is ready: a page that is
  /// being read, one that failed, or nothing.
  final LoadStatus moreStatus;

  /// Whether the server has older receipts than these.
  final bool hasMore;

  @override
  List<Object?> get fields => [
    status,
    unfinished,
    receipts,
    moreStatus,
    hasMore,
  ];
}

/// One deletion.
final class DeletionRow extends ValueEqual {
  const DeletionRow({
    required this.id,
    required this.statusText,
    required this.reason,
    required this.dateText,
    required this.countText,
    required this.namesText,
    required this.isUnderWay,
    required this.needsAttention,
    required this.offersDismiss,
    required this.details,
  });

  final String id;
  final String statusText;

  /// Why it was refused, or why its result is not known. Null for any other.
  final String? reason;

  /// When it was sent. Null while not known.
  final String? dateText;

  /// How many tracks it has. Null while not known.
  final String? countText;

  /// The names of its tracks, as `trackNamesText` gives them. Null while none
  /// is known, and for a receipt, whose names are read by themselves.
  final String? namesText;

  /// Whether it is not over yet.
  final bool isUnderWay;

  /// Whether it is over and some track may not have been deleted.
  final bool needsAttention;
  final bool offersDismiss;

  /// Null while it is closed.
  final DeletionDetails? details;

  @override
  List<Object?> get fields => [
    id,
    statusText,
    reason,
    dateText,
    countText,
    namesText,
    isUnderWay,
    needsAttention,
    offersDismiss,
    details,
  ];
}

/// The tracks of an open deletion.
final class DeletionDetails extends ValueEqual {
  DeletionDetails({required this.status, List<DeletionTrack> tracks = const []})
    : tracks = List.unmodifiable(tracks);

  final LoadStatus status;

  /// Empty until [status] is ready.
  final List<DeletionTrack> tracks;

  @override
  List<Object?> get fields => [status, tracks];
}

/// One track of a deletion.
final class DeletionTrack extends ValueEqual {
  const DeletionTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.outcomeText,
    required this.wasNotDeleted,
  });

  final String id;

  /// Null until it was looked up.
  final String? title;

  /// Null while not known.
  final String? artist;

  /// What became of it. Null until the server has said it.
  final String? outcomeText;

  /// Whether it is over for this track without a deletion.
  final bool wasNotDeleted;

  @override
  List<Object?> get fields => [id, title, artist, outcomeText, wasNotDeleted];
}
