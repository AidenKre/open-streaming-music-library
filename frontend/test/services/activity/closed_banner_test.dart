// Which items show their closed banner again when there is one more of them.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/download/download_queue.dart';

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
  Map<UploadItemState, int> byState,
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
        _reportUploads(fakes, container, {UploadItemState.failed: count}),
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
        _reportUploads(fakes, container, {UploadItemState.reviewReady: count}),
    comesBack: true,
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
  test('one more failure, refusal or upload to review opens the closed banner '
      'of its kind again; one more track on its way does not', () async {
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

void _waitingUploadTests() {
  test('the closed banner of the uploads to review or to compare comes back '
      'when there are more of them, not when there are fewer', () async {
    for (final (id, state) in [
      ('upload:review', UploadItemState.reviewReady),
      ('upload:duplicates', UploadItemState.duplicateConflict),
    ]) {
      final fakes = ActivityFakes();
      final container = fakes.container()
        ..listen(activityFeedProvider, (_, _) {});
      Future<bool> isClosedAt(int count) async {
        _reportUploads(fakes, container, {state: count});
        await container.pump();
        final item = container.read(activityFeedProvider).single;
        expect(item.id, id);
        return item.dismissedFromBanner;
      }

      expect(await isClosedAt(2), isFalse);
      container.read(activityFeedCommandsProvider).dismissFromBanner(id);
      expect(await isClosedAt(1), isTrue, reason: id);
      expect(await isClosedAt(3), isFalse, reason: id);
    }
  });
}

void main() {
  _oneMoreTests();
  _waitingUploadTests();
}
