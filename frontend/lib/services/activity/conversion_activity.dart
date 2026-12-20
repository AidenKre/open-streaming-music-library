import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';

/// At most two items from `conversionJobsProvider`, in this order, both to
/// `OpenConversions` and with no progress (the server reports none).
///
/// - Queued or running jobs: id `conversion:active`, info,
///   "Converting 1 track" / "Converting 3 tracks".
/// - Failed jobs: id `conversion:failed`, error,
///   "1 conversion failed" / "3 conversions failed".
final conversionActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);
