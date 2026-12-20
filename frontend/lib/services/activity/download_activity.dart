import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';

/// At most two items from the download manager's queue, live, in this order,
/// both to `OpenDownloads`.
///
/// - Queued or active jobs: id `download:active`, info,
///   "Downloading 1 track" / "Downloading 3 tracks". Progress is known only
///   when that is a single active job that has reported some (above 0: a job
///   starts at 0 before anything is known); otherwise null.
/// - Failed jobs: id `download:failed`, error,
///   "1 download failed" / "3 downloads failed", no progress.
final downloadActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);
