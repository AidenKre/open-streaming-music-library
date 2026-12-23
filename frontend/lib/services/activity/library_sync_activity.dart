import 'package:frontend/models/activity/activity_item.dart';
import 'package:riverpod/riverpod.dart';

final librarySyncActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);

final librarySyncWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => throw UnimplementedError(),
);
