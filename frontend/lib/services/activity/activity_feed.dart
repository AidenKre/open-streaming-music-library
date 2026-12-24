import 'package:flutter/foundation.dart' show listEquals;
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:riverpod/riverpod.dart';

abstract interface class ActivityFeedCommands {
  /// Closes the banner of [id], which stays in the feed. Does nothing when it
  /// has none: it is over, or not in the feed.
  void dismissFromBanner(String id);

  /// Takes those of [ids] that are over out of the feed; the others stay.
  void removeEnded(Iterable<String> ids);
}

/// Every job and condition as one list, read from the sources of
/// `activitySourcesProvider`, in the order the items first appeared.
///
/// - An item a source still reports takes that report's fields and keeps its
///   place and its [ActivityItem.dismissedFromBanner].
/// - One no source reports any more stays, [ActivityItem.cleared], under its
///   [ActivityItem.endedTitle], until it is dismissed. A condition or a count
///   whose banner was dismissed before leaves at once. Work
///   ([ActivityItem.isWork]) stays then too: the user has yet to see that it
///   has ended.
/// - One whose id is in `activityWithdrawnIdsProvider` leaves at once.
/// - A cleared item that is reported again is no longer cleared, and one that
///   had left is a new item. The banner of neither is dismissed.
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
    ref.listen(activityWithdrawnIdsProvider, (_, _) => _update());
    return _reports();
  }

  /// Assigns only when the merged list differs, so watchers of an unchanged
  /// feed do not rebuild on every progress tick.
  void _update() {
    final next = _merge(
      state,
      _reports(),
      withdrawn: ref.read(activityWithdrawnIdsProvider),
    );
    if (!listEquals(next, state)) state = next;
  }

  List<ActivityItem> _reports() => [
    for (final source in ref.read(activitySourcesProvider)) ...ref.read(source),
  ];

  @override
  void removeEnded(Iterable<String> ids) => throw UnimplementedError();

  @override
  void dismissFromBanner(String id) {
    final index = state.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final item = state[index];
    final next = [...state];
    if (item.cleared) {
      next.removeAt(index);
    } else {
      next[index] = item.flagged(cleared: false, dismissedFromBanner: true);
    }
    state = next;
  }
}

List<ActivityItem> _merge(
  List<ActivityItem> previous,
  List<ActivityItem> reports, {
  required Set<String> withdrawn,
}) {
  final reported = {for (final report in reports) report.id: report};
  final merged = <ActivityItem>[];
  for (final old in previous) {
    final report = reported.remove(old.id);
    if (report != null) {
      final risen = report.severity.index > old.severity.index;
      merged.add(
        report.flagged(
          cleared: false,
          dismissedFromBanner: old.dismissedFromBanner && !risen,
        ),
      );
    } else if ((old.isWork || !old.dismissedFromBanner) &&
        !withdrawn.contains(old.id)) {
      merged.add(old.flagged(cleared: true, dismissedFromBanner: false));
    }
  }
  merged.addAll(reported.values);
  return merged;
}

final activityFeedProvider = NotifierProvider<ActivityFeed, List<ActivityItem>>(
  ActivityFeed.new,
);

final activityFeedCommandsProvider = Provider<ActivityFeedCommands>(
  (ref) => ref.watch(activityFeedProvider.notifier),
);
