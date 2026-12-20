import 'package:frontend/models/activity/activity_item.dart';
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
  List<ActivityItem> build() => throw UnimplementedError();

  @override
  void dismissFromBanner(String id) => throw UnimplementedError();
}

final activityFeedProvider = NotifierProvider<ActivityFeed, List<ActivityItem>>(
  ActivityFeed.new,
);

final activityFeedCommandsProvider = Provider<ActivityFeedCommands>(
  (ref) => ref.watch(activityFeedProvider.notifier),
);
