import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:riverpod/riverpod.dart';

/// The conversion jobs under way and the failed ones, an item each. The ids are
/// fixed, so a closed "failed" banner also hides failures that come later,
/// until no failed job is left.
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
        endedTitle: 'Conversions ended',
        isWork: true,
      ),
    if (failed > 0)
      ActivityItem(
        id: 'conversion:failed',
        kind: ActivityKind.conversion,
        severity: ActivitySeverity.error,
        title: countText(failed, '1 conversion failed', 'conversions failed'),
        destination: const OpenConversions(),
        endedTitle: 'No failed conversions left',
        isWork: false,
      ),
  ];
});
