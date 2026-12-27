import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/activity/download_activity.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';

import '../../helpers/activity_fakes.dart';

class _OfflineNotifier extends OfflineModeNotifier {
  @override
  bool build() => true;
}

/// The adapter's items for [jobs] while the app is offline.
List<ActivityItem> _offlineItemsFor(List<DownloadJob> jobs) {
  final downloads = FakeDownloadManager()..put(jobs);
  final container = ProviderContainer.test(
    overrides: [
      downloadManagerProvider.overrideWithValue(downloads),
      offlineModeProvider.overrideWith(_OfflineNotifier.new),
    ],
  );
  return container.read(downloadActivityProvider);
}

void _offlineTests() {
  group('download items while offline', () {
    test('queued jobs read as paused, with no progress', () {
      final items = _offlineItemsFor([
        downloadJob('a', const Queued()),
        downloadJob('b', const Queued()),
        downloadJob('c', const Queued()),
      ]);
      expect(items, const [
        ActivityItem(
          id: 'download:active',
          kind: ActivityKind.download,
          severity: ActivitySeverity.info,
          title: 'Download paused: 3 tracks',
          destination: OpenDownloads(),
          endedTitle: 'Downloads ended',
          isWork: true,
        ),
      ]);
    });

    test('a single active job reads as paused, and its progress is null', () {
      final item = _offlineItemsFor([
        downloadJob('a', const Active(progress: 0.5)),
      ]).single;
      expect(item.title, 'Download paused: 1 track');
      expect(item.progress, isNull);
    });
  });
}

void main() {
  _offlineTests();
}
