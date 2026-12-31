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
/// `activitySourcesProvider`, in the order the items first appeared. What
/// begins and ends while nobody listens to the feed is missing from it.
///
/// - An item a source still reports takes that report's fields and keeps its
///   place and its [ActivityItem.dismissedFromBanner].
/// - One no source reports any more stays, [ActivityItem.cleared], under its
///   [ActivityItem.endedTitle], until it is removed. A condition or a count
///   whose banner was dismissed before leaves at once. Work
///   ([ActivityItem.isWork]) stays then too: the user has yet to see that it
///   has ended.
/// - One whose id is in `activityWithdrawnIdsProvider` leaves at once.
/// - A cleared item that is reported again is no longer cleared, and one that
///   had left is a new item. The banner of neither is dismissed.
/// - A dismissed item whose report is more severe than before, has a higher
///   [ActivityItem.count], or is the first to be an [ActivityItem.isOutcome],
///   shows its banner again: the user has not seen the new one.
/// - An item that [ActivityItem.staysClosed] has no banner, also as a new item,
///   and shows it again once its adapter no longer says so.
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

  void _update() => _set(
    _merge(
      state,
      _reports(),
      withdrawn: ref.read(activityWithdrawnIdsProvider),
    ),
  );

  /// Assigns only a list that differs, so watchers of an unchanged feed do not
  /// rebuild on every progress tick.
  void _set(List<ActivityItem> next) {
    if (!listEquals(next, state)) state = next;
  }

  List<ActivityItem> _reports() => [
    for (final source in ref.read(activitySourcesProvider))
      for (final item in ref.read(source))
        item.flagged(cleared: false, dismissedFromBanner: item.staysClosed),
  ];

  @override
  void dismissFromBanner(String id) {
    final closed = state
        .where((item) => item.id == id && !item.cleared)
        .firstOrNull;
    if (closed == null) return;
    _set([
      for (final item in state)
        item.id == id
            ? item.flagged(cleared: false, dismissedFromBanner: true)
            : item,
    ]);
    ref.read(activityBannerClosedProvider)(closed);
  }

  @override
  void removeEnded(Iterable<String> ids) {
    final asked = ids.toSet();
    _set([
      for (final item in state)
        if (!item.cleared || !asked.contains(item.id)) item,
    ]);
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
      merged.add(
        report.flagged(
          cleared: false,
          dismissedFromBanner:
              report.staysClosed ||
              (old.dismissedFromBanner &&
                  !old.staysClosed &&
                  !_isWorse(report, old)),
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

/// Whether [report] tells something that the banner of [old] did not.
bool _isWorse(ActivityItem report, ActivityItem old) {
  final (now, before) = (report.count, old.count);
  return report.severity.index > old.severity.index ||
      (report.isOutcome && !old.isOutcome) ||
      (now != null && before != null && now > before);
}

final activityFeedProvider = NotifierProvider<ActivityFeed, List<ActivityItem>>(
  ActivityFeed.new,
);

final activityFeedCommandsProvider = Provider<ActivityFeedCommands>(
  (ref) => ref.watch(activityFeedProvider.notifier),
);
