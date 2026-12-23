import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/value_equal.dart';

enum ActivityKind {
  upload,
  deletion,
  conversion,
  download,
  offline,
  serverBlocked,
  librarySync,
  staleDownloads,

  /// Unsent edits in conflict or refused, which the user has to resolve.
  editsToAnswer,

  /// Unsent edits that go out by themselves.
  waitingEdits,
  possibleDuplicates,
}

enum ActivitySeverity { info, warning, error }

/// One entry of the activity feed.
///
/// An adapter reports the items whose condition holds now, leaving [cleared]
/// and [dismissedFromBanner] false; only the feed sets them.
final class ActivityItem extends ValueEqual {
  const ActivityItem({
    required this.id,
    required this.kind,
    required this.severity,
    required this.title,
    this.destination,
    this.detail,
    this.endedTitle,
    this.progress,
    this.cleared = false,
    this.dismissedFromBanner = false,
  });

  /// Stable for as long as the condition is the same one, and unique across
  /// adapters.
  final String id;

  final ActivityKind kind;
  final ActivitySeverity severity;
  final String title;

  /// A sentence below the title.
  final String? detail;

  /// The title once the condition is over; null keeps [title].
  final String? endedTitle;

  /// Where pressing the item goes; null: pressing it does nothing.
  final Destination? destination;

  /// 0 to 1; null when unknown.
  final double? progress;

  /// The condition no longer holds.
  final bool cleared;

  /// Its banner was closed. Kept in memory only.
  final bool dismissedFromBanner;

  /// This item with the two flags only the feed sets. A cleared item has no
  /// progress and no detail; one with an [endedTitle] stands under it and
  /// leads nowhere.
  ActivityItem flagged({
    required bool cleared,
    required bool dismissedFromBanner,
  }) {
    final ended = cleared ? endedTitle : null;
    return ActivityItem(
      id: id,
      kind: kind,
      severity: severity,
      title: ended ?? title,
      detail: cleared ? null : detail,
      endedTitle: endedTitle,
      destination: ended == null ? destination : null,
      progress: cleared ? null : progress,
      cleared: cleared,
      dismissedFromBanner: dismissedFromBanner,
    );
  }

  @override
  List<Object?> get fields => [
    id,
    kind,
    severity,
    title,
    detail,
    endedTitle,
    destination,
    progress,
    cleared,
    dismissedFromBanner,
  ];
}
