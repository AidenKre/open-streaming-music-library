import 'package:frontend/models/activity/activity_item.dart';
import 'package:riverpod/riverpod.dart';

final offlineActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);

final offlineWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => throw UnimplementedError(),
);
