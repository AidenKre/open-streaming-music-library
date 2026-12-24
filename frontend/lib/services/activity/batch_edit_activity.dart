import 'package:frontend/models/activity/activity_item.dart';
import 'package:riverpod/riverpod.dart';

/// Each edit of a whole album or artist that the server saves in the
/// background, and each saved one whose files it has still to write.
final batchEditActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);
