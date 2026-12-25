import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/download_activity.dart';
import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/activity_fakes.dart';

/// The adapter's items for [jobs].
List<ActivityItem> _itemsFor(List<DownloadJob> jobs) {
  final fakes = ActivityFakes();
  final container = fakes.container();
  fakes.downloads.put(jobs);
  return container.read(downloadActivityProvider);
}

const _failed = Failed(message: 'no');
const _done = Completed(sizeBytes: 1);

void _itemTests() {
  group('download items', () {
    test('one for the jobs under way, one for the failed', () {
      final items = _itemsFor([
        downloadJob('a', _failed),
        downloadJob('b', const Queued()),
        downloadJob('c', const Active(progress: 0.5)),
        downloadJob('d', _done),
      ]);
      expect(items, const [
        ActivityItem(
          id: 'download:active',
          kind: ActivityKind.download,
          severity: ActivitySeverity.info,
          title: 'Downloading 2 tracks',
          destination: OpenDownloads(),
          endedTitle: 'Downloads ended',
          isWork: true,
        ),
        ActivityItem(
          id: 'download:failed',
          kind: ActivityKind.download,
          severity: ActivitySeverity.error,
          title: '1 download failed',
          destination: OpenDownloads(),
          endedTitle: 'No failed downloads left',
          isWork: false,
          problemCount: 1,
        ),
      ]);
    });

    test('words one and many; completed jobs have no item', () {
      final items = _itemsFor([
        downloadJob('a', const Queued()),
        downloadJob('b', _failed),
        downloadJob('c', _failed),
      ]);
      expect(
        [for (final item in items) item.title],
        ['Downloading 1 track', '2 downloads failed'],
      );
      expect(_itemsFor([downloadJob('a', _done)]), isEmpty);
    });
  });
}

void _progressTests() {
  group('download progress', () {
    test('is a single active job\'s own', () {
      final item = _itemsFor([
        downloadJob('a', const Active(progress: 0.25)),
        downloadJob('b', _done),
      ]).single;
      expect(item.progress, 0.25);
    });

    test('is null, never 0, while unknown', () {
      for (final jobs in [
        [downloadJob('a', const Queued())],
        // Started, nothing reported yet.
        [downloadJob('a', const Active())],
        [
          downloadJob('a', const Active(progress: 0.5)),
          downloadJob('b', const Queued()),
        ],
      ]) {
        expect(_itemsFor(jobs).single.progress, isNull);
      }
    });

    test('follows the manager', () {
      final fakes = ActivityFakes();
      final container = fakes.container();
      container.listen(downloadActivityProvider, (_, _) {});
      expect(container.read(downloadActivityProvider), isEmpty);
      for (final progress in [0.2, 0.8]) {
        fakes.downloads.put([downloadJob('a', Active(progress: progress))]);
        expect(
          container.read(downloadActivityProvider).single.progress,
          progress,
        );
      }
      fakes.downloads.put(const []);
      expect(container.read(downloadActivityProvider), isEmpty);
    });
  });
}

void main() {
  _itemTests();
  _progressTests();
}
