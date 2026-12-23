import 'package:frontend/models/activity/activity_item.dart';
import 'package:riverpod/riverpod.dart';

final staleDownloadsActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);

final staleDownloadsWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => throw UnimplementedError(),
);
