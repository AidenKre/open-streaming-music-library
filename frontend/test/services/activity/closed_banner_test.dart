// Which items show their closed banner again when there is one more of them.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';

import '../../helpers/activity_fakes.dart';

typedef _Case = ({
  String id,
  void Function(ActivityFakes fakes, ProviderContainer container, int count)
  report,
  bool comesBack,
});

void _reportUploads(
  ActivityFakes fakes,
  ProviderContainer container,
  Map<String, int> byState,
) => container.read(fakes.overview.notifier).set(uploadsInStates(byState));

final List<_Case> _cases = [
  (
    id: 'download:failed',
    report: (fakes, _, count) => fakes.downloads.put([
      for (var i = 0; i < count; i++)
        downloadJob('track-$i', const Failed(message: 'no')),
    ]),
    comesBack: true,
  ),
  (
    id: 'conversion:failed',
    report: (fakes, _, count) => fakes.conversions.put([
      for (var i = 0; i < count; i++)
        conversionJob(i, const ConversionFailed(message: 'no')),
    ]),
    comesBack: true,
  ),
  (
    id: 'upload:attention',
    report: (fakes, container, count) =>
        _reportUploads(fakes, container, {ServerItemState.failed: count}),
    comesBack: true,
  ),
  (
    id: 'edit:unanswered',
    report: (fakes, _, count) =>
        fakes.conditions.edits(conflicted: 1, rejected: count - 1),
    comesBack: true,
  ),
  (
    id: 'upload:review',
    report: (fakes, container, count) =>
        _reportUploads(fakes, container, {ServerItemState.reviewReady: count}),
    comesBack: false,
  ),
  (
    id: 'download:active',
    report: (fakes, _, count) => fakes.downloads.put([
      for (var i = 0; i < count; i++) downloadJob('track-$i', const Queued()),
    ]),
    comesBack: false,
  ),
];

void _oneMoreTests() {
  test('one more failure or refusal opens the closed banner of its kind '
      'again; one more track or file on its way does not', () async {
    for (final (:id, :report, :comesBack) in _cases) {
      final fakes = ActivityFakes();
      final container = fakes.container()
        ..listen(activityFeedProvider, (_, _) {});
      report(fakes, container, 2);
      await container.pump();
      container.read(activityFeedCommandsProvider).dismissFromBanner(id);

      report(fakes, container, 3);
      await container.pump();
      final item = container.read(activityFeedProvider).single;
      expect(item.id, id);
      expect(item.dismissedFromBanner, !comesBack, reason: id);
    }
  });
}

void main() {
  _oneMoreTests();
}
