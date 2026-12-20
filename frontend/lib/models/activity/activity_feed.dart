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
class ActivityFeed extends Notifier<List<ActivityItem>>
    implements ActivityFeedCommands {
  @override
  List<ActivityItem> build() {
    for (final source in ref.watch(activitySourcesProvider)) {
      ref.listen(source, (_, _) {
        state = _merge(state, _reports());
      });
    }
    return _merge(const [], _reports());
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
      next[index] = _with(
        item,
        progress: item.progress,
        cleared: false,
        dismissed: true,
      );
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
      merged.add(
        _with(
          report,
          progress: report.progress,
          cleared: false,
          dismissed: old.dismissedFromBanner,
        ),
      );
    } else if (!old.dismissedFromBanner) {
      merged.add(_with(old, progress: null, cleared: true, dismissed: false));
    }
  }
  merged.addAll(reported.values);
  return merged;
}

ActivityItem _with(
  ActivityItem item, {
  required double? progress,
  required bool cleared,
  required bool dismissed,
}) => ActivityItem(
  id: item.id,
  kind: item.kind,
  severity: item.severity,
  title: item.title,
  destination: item.destination,
  progress: progress,
  cleared: cleared,
  dismissedFromBanner: dismissed,
);

final activityFeedProvider = NotifierProvider<ActivityFeed, List<ActivityItem>>(
  ActivityFeed.new,
);

final activityFeedCommandsProvider = Provider<ActivityFeedCommands>(
  (ref) => ref.watch(activityFeedProvider.notifier),
);
