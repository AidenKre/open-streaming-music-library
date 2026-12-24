import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/activity_registration.dart';

import '../../helpers/activity_fakes.dart';

final _source = testValue(const <ActivityItem>[]);

ProviderContainer _container() {
  final source = Provider((ref) => ref.watch(_source));
  final container = ProviderContainer.test(
    overrides: [
      activitySourcesProvider.overrideWithValue([source]),
    ],
  );
  container.listen(activityFeedProvider, (_, _) {});
  return container;
}

Future<void> _report(ProviderContainer container, ActivityItem item) async {
  container.read(_source.notifier).set([item]);
  await container.pump();
}

Future<void> _dismiss(ProviderContainer container, String id) async {
  container.read(activityFeedCommandsProvider).dismissFromBanner(id);
  await container.pump();
}

ActivityItem _deletion(ActivitySeverity severity, String title) => ActivityItem(
  id: 'deletion:op-1',
  kind: ActivityKind.deletion,
  severity: severity,
  title: title,
  destination: const OpenDeletionJobs(),
  endedTitle: 'Deletion ended',
  isWork: true,
);

ActivityItem _upload(ActivitySeverity severity, String title) => ActivityItem(
  id: 'upload:run-1',
  kind: ActivityKind.upload,
  severity: severity,
  title: title,
  destination: const OpenUploads(),
  endedTitle: 'Upload of X ended',
  isWork: true,
);

void _severityRiseTests() {
  group('a dismissed item whose severity rises', () {
    test('shows its banner again when the deletion then fails', () async {
      final container = _container();
      addTearDown(container.dispose);
      await _report(
        container,
        _deletion(ActivitySeverity.info, 'Deleting 40 tracks'),
      );
      await _dismiss(container, 'deletion:op-1');

      await _report(
        container,
        _deletion(ActivitySeverity.error, 'Could not delete 40 tracks'),
      );

      final item = container.read(activityFeedProvider).single;
      expect(item.severity, ActivitySeverity.error);
      expect(item.dismissedFromBanner, isFalse);
    });

    test('shows its banner again when the upload then needs its folder, '
        'and stays closed while the severity holds', () async {
      final container = _container();
      addTearDown(container.dispose);
      await _report(container, _upload(ActivitySeverity.info, 'Uploading X'));
      await _dismiss(container, 'upload:run-1');

      await _report(
        container,
        _upload(ActivitySeverity.warning, 'Choose the folder again for X'),
      );
      expect(
        container.read(activityFeedProvider).single.dismissedFromBanner,
        isFalse,
      );

      await _dismiss(container, 'upload:run-1');
      await _report(
        container,
        _upload(ActivitySeverity.warning, 'Choose the folder again for X'),
      );
      expect(
        container.read(activityFeedProvider).single.dismissedFromBanner,
        isTrue,
      );
    });
  });
}

void main() {
  _severityRiseTests();
}
