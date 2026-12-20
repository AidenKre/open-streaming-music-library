import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';

/// At most two items from `conversionJobsProvider`, in this order, both to
/// `OpenConversions` and with no progress (the server reports none).
///
/// - Queued or running jobs: id `conversion:active`, info,
///   "Converting 1 track" / "Converting 3 tracks".
/// - Failed jobs: id `conversion:failed`, error,
///   "1 conversion failed" / "3 conversions failed". The id is fixed, so
///   closing its banner also hides the banner of any failure that comes
///   later, until no failed job is left. This is the intended behaviour.
final conversionActivityProvider = Provider<List<ActivityItem>>((ref) {
  final jobs = ref.watch(conversionJobsProvider);
  final active = jobs.where((job) => job.isActive).length;
  final failed = jobs.where((job) => job.isFailed).length;
  return [
    if (active > 0)
      ActivityItem(
        id: 'conversion:active',
        kind: ActivityKind.conversion,
        severity: ActivitySeverity.info,
        title: 'Converting ${countText(active, '1 track', 'tracks')}',
        destination: const OpenConversions(),
      ),
    if (failed > 0)
      ActivityItem(
        id: 'conversion:failed',
        kind: ActivityKind.conversion,
        severity: ActivitySeverity.error,
        title: countText(failed, '1 conversion failed', 'conversions failed'),
        destination: const OpenConversions(),
      ),
  ];
});
