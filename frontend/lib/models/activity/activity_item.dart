import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination.dart';

enum ActivityKind { upload, deletion, conversion, download }

enum ActivitySeverity { info, warning, error }

/// One entry of the activity feed. Value-equal.
///
/// An adapter reports the items whose condition holds now, leaving [cleared]
/// and [dismissedFromBanner] false; only the feed sets them.
@immutable
final class ActivityItem {
  const ActivityItem({
    required this.id,
    required this.kind,
    required this.severity,
    required this.title,
    required this.destination,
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

  /// Where tapping the item goes.
  final Destination destination;

  /// 0 to 1; null when unknown.
  final double? progress;

  /// The condition no longer holds.
  final bool cleared;

  /// Its banner was closed. Kept in memory only.
  final bool dismissedFromBanner;

  /// This item with the two flags only the feed sets. A cleared item has no
  /// progress.
  ActivityItem flagged({
    required bool cleared,
    required bool dismissedFromBanner,
  }) => ActivityItem(
    id: id,
    kind: kind,
    severity: severity,
    title: title,
    destination: destination,
    progress: cleared ? null : progress,
    cleared: cleared,
    dismissedFromBanner: dismissedFromBanner,
  );

  @override
  bool operator ==(Object other) =>
      other is ActivityItem &&
      other.id == id &&
      other.kind == kind &&
      other.severity == severity &&
      other.title == title &&
      other.destination == destination &&
      other.progress == progress &&
      other.cleared == cleared &&
      other.dismissedFromBanner == dismissedFromBanner;

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    severity,
    title,
    destination,
    progress,
    cleared,
    dismissedFromBanner,
  );

  @override
  String toString() =>
      'ActivityItem($id, ${kind.name}, ${severity.name}, "$title", '
      '$destination, progress: $progress, cleared: $cleared, '
      'dismissed: $dismissedFromBanner)';
}
