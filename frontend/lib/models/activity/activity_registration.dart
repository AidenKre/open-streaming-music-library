import 'package:frontend/models/activity/activity_item.dart';
import 'package:riverpod/riverpod.dart';

/// The one place an activity adapter is registered: each provider here gives
/// the items whose condition holds now.
final activitySourcesProvider = Provider<List<Provider<List<ActivityItem>>>>(
  (ref) => throw UnimplementedError(),
);
