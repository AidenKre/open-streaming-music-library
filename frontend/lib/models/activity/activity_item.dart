import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/value_equal.dart';

enum ActivityKind {
  upload,
  deletion,
  conversion,
  download,

  /// An edit of a whole album or artist that the server saves in the
  /// background, and the files it writes after such a save.
  batchEdit,
  offline,
  serverBlocked,
  librarySync,
  staleDownloads,

  /// Unsent edits in conflict or refused, which the user has to resolve.
  editsToAnswer,

  /// Unsent edits that go out by themselves, some perhaps only once the
  /// server's admin has acted.
  waitingEdits,
  possibleDuplicates,
}

enum ActivitySeverity { info, warning, error }

/// One entry of the activity feed.
///
/// An adapter reports the work that is not over or did not do all it was asked
/// to, the conditions that hold and the counts above 0. It leaves [cleared] and
/// [dismissedFromBanner] false; only the feed sets them, the second one also
/// when the adapter says [staysClosed].
final class ActivityItem extends ValueEqual {
  const ActivityItem({
    required this.id,
    required this.kind,
    required this.severity,
    required this.title,
    required this.endedTitle,
    required this.isWork,
    this.destination,
    this.detail,
    this.progress,
    this.count,
    this.isOutcome = false,
    this.staysClosed = false,
    this.cleared = false,
    this.dismissedFromBanner = false,
  });

  /// Stable for as long as it is the same work, condition or count, and unique
  /// across adapters.
  final String id;

  final ActivityKind kind;
  final ActivitySeverity severity;
  final String title;

  /// A sentence below the title.
  final String? detail;

  /// The title once the item is over.
  final String endedTitle;

  /// Whether it stands for work that ran, as an upload or a deletion does, and
  /// not for a condition or a count.
  final bool isWork;

  /// Where pressing the item goes; null: pressing it does nothing.
  final Destination? destination;

  /// 0 to 1; null when unknown.
  final double? progress;

  /// How many failures, refusals or files to look at this one item stands for;
  /// null for any other item. A closed banner comes back when it rises.
  final int? count;

  /// It says what came of work that did not simply succeed, or that this is not
  /// known, where its earlier reports only said how the work stood. A banner
  /// closed on one of those comes back for it.
  final bool isOutcome;

  /// Its adapter remembers that its banner was closed and has nothing to tell
  /// that is new since. The banner comes back once this is false again.
  final bool staysClosed;

  /// It is over: its adapter no longer reports it.
  final bool cleared;

  /// Its banner was closed. The feed keeps that in memory only.
  final bool dismissedFromBanner;

  /// This item with the two flags only the feed sets. A cleared item stands
  /// under its [endedTitle], has no progress and no detail, and leads nowhere.
  ActivityItem flagged({
    required bool cleared,
    required bool dismissedFromBanner,
  }) => ActivityItem(
    id: id,
    kind: kind,
    severity: severity,
    title: cleared ? endedTitle : title,
    detail: cleared ? null : detail,
    endedTitle: endedTitle,
    isWork: isWork,
    destination: cleared ? null : destination,
    progress: cleared ? null : progress,
    count: count,
    isOutcome: isOutcome,
    staysClosed: staysClosed,
    cleared: cleared,
    dismissedFromBanner: dismissedFromBanner,
  );

  @override
  List<Object?> get fields => [
    id,
    kind,
    severity,
    title,
    detail,
    endedTitle,
    isWork,
    destination,
    progress,
    count,
    isOutcome,
    staysClosed,
    cleared,
    dismissedFromBanner,
  ];
}
