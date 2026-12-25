import 'dart:math';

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
  endedTitle: 'Deleted 40 tracks',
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

ActivityItem _failed(
  int? count, {
  ActivitySeverity severity = ActivitySeverity.error,
}) => ActivityItem(
  id: 'download:failed',
  kind: ActivityKind.download,
  severity: severity,
  title: 'Failed',
  endedTitle: 'None left',
  isWork: false,
  problemCount: count,
);

void _problemCountTests() {
  test('a closed banner is there again when more problems are reported than '
      'the last time, not for as many or fewer', () async {
    final container = _container();
    Future<bool> closedAfter(int count) async {
      await _report(container, _failed(count));
      return container.read(activityFeedProvider).single.dismissedFromBanner;
    }

    await _report(container, _failed(2));
    await _dismiss(container, 'download:failed');
    expect(await closedAfter(2), isTrue);
    expect(await closedAfter(1), isTrue);
    // The one that went was tried again and failed again.
    expect(await closedAfter(2), isFalse);
    expect(await closedAfter(1), isFalse);
  });

  test('through any mix of reports a banner stays closed exactly until its '
      'severity or its number of problems rises', () async {
    final random = Random(11);
    final container = _container();
    var last = _failed(1);
    var isClosed = false;
    await _report(container, last);
    for (var step = 0; step < 300; step++) {
      if (random.nextInt(3) == 0) {
        await _dismiss(container, 'download:failed');
        isClosed = true;
      }
      final next = _failed(
        random.nextInt(4) == 0 ? null : 1 + random.nextInt(3),
        severity:
            ActivitySeverity.values[random.nextInt(4) == 0
                ? random.nextInt(3)
                : last.severity.index],
      );
      await _report(container, next);
      final (before, now) = (last.problemCount, next.problemCount);
      if (next.severity.index > last.severity.index) isClosed = false;
      if (before != null && now != null && now > before) isClosed = false;
      last = next;
      expect(
        container.read(activityFeedProvider).single,
        next.flagged(cleared: false, dismissedFromBanner: isClosed),
        reason: 'step $step',
      );
    }
  });
}

void main() {
  _severityRiseTests();
  _problemCountTests();
}
