import 'package:flutter/foundation.dart' show listEquals;
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/activity/activity_registration.dart';
import 'package:riverpod/riverpod.dart';

abstract interface class ActivityFeedCommands {
  /// Closes the banner of [id]. The item stays in the feed while its
  /// condition holds; a cleared one leaves at once. An unknown [id] does
  /// nothing.
  void dismissFromBanner(String id);
}

/// Every job and condition as one list, read from the sources of
/// `activitySourcesProvider`, in the order the items first appeared.
///
/// - An item a source still reports takes that report's fields and keeps its
///   place and its [ActivityItem.dismissedFromBanner].
/// - One no source reports any more leaves if its banner was dismissed.
///   Otherwise it stays, [ActivityItem.cleared], with no progress.
/// - A cleared item that is reported again is no longer cleared. One that
///   had left comes back as a new item, its banner not dismissed.
/// - A dismissed item whose report is more severe than before shows its
///   banner again: the user has not seen the new condition. An equal or
///   lower severity keeps the dismissal.
class ActivityFeed extends Notifier<List<ActivityItem>>
    implements ActivityFeedCommands {
  @override
  List<ActivityItem> build() {
    for (final source in ref.watch(activitySourcesProvider)) {
      ref.listen(source, (_, _) => _update());
    }
    return _merge(const [], _reports());
  }

  /// Assigns only when the merged list differs, so watchers of an unchanged
  /// feed do not rebuild on every progress tick.
  void _update() {
    final next = _merge(state, _reports());
    if (!listEquals(next, state)) state = next;
  }

  List<ActivityItem> _reports() => [
    for (final source in ref.read(activitySourcesProvider)) ...ref.read(source),
  ];

  @override
  void dismissFromBanner(String id) {
    final index = state.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final item = state[index];
    final next = [...state];
    if (item.cleared) {
      next.removeAt(index);
    } else {
      next[index] = _flagged(item, cleared: false, dismissed: true);
    }
    state = next;
  }
}

List<ActivityItem> _merge(
  List<ActivityItem> previous,
  List<ActivityItem> reports,
) {
  final reported = {for (final report in reports) report.id: report};
  final merged = <ActivityItem>[];
  for (final old in previous) {
    final report = reported.remove(old.id);
    if (report != null) {
      final risen = report.severity.index > old.severity.index;
      merged.add(
        _flagged(
          report,
          cleared: false,
          dismissed: old.dismissedFromBanner && !risen,
        ),
      );
    } else if (!old.dismissedFromBanner) {
      merged.add(_flagged(old, cleared: true, dismissed: false));
    }
  }
  merged.addAll(reported.values);
  return merged;
}

/// [item] with the two flags only the feed sets. A cleared item has no
/// progress.
ActivityItem _flagged(
  ActivityItem item, {
  required bool cleared,
  required bool dismissed,
}) => ActivityItem(
  id: item.id,
  kind: item.kind,
  severity: item.severity,
  title: item.title,
  destination: item.destination,
  progress: cleared ? null : item.progress,
  cleared: cleared,
  dismissedFromBanner: dismissed,
);

final activityFeedProvider = NotifierProvider<ActivityFeed, List<ActivityItem>>(
  ActivityFeed.new,
);

final activityFeedCommandsProvider = Provider<ActivityFeedCommands>(
  (ref) => ref.watch(activityFeedProvider.notifier),
);
