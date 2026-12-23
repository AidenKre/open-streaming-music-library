import 'package:frontend/models/activity/activity_item.dart';
import 'package:riverpod/riverpod.dart';

final serverBlockedActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);
