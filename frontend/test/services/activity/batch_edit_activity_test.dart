import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/batch_edit_activity.dart';
import 'package:frontend/services/batch_edit_follower.dart';

import '../../helpers/activity_fakes.dart';

void main() {
  _itemTests();
  _endTests();
}

void _itemTests() {
  test('each running edit has an item under the name from before the edit, '
      'with the progress the server gave and none before that', () {
    final fakes = ActivityFakes();
    final container = fakes.container();
    fakes.sentBatches = [
      sentBatch('album', album: 'Morning', artist: 'The Band'),
      sentBatch('artist', artist: 'The Band'),
    ];
    container
        .read(followedBatchEditsProvider.notifier)
        .set(FollowedBatchEdits(progress: {'artist': 0.25}));

    expect(container.read(batchEditActivityProvider), const [
      ActivityItem(
        id: 'batch-edit:album',
        kind: ActivityKind.batchEdit,
        severity: ActivitySeverity.info,
        title: 'Editing Morning — The Band',
        endedTitle: 'Edit of Morning — The Band ended',
        isWork: true,
      ),
      ActivityItem(
        id: 'batch-edit:artist',
        kind: ActivityKind.batchEdit,
        severity: ActivitySeverity.info,
        title: 'Editing The Band',
        endedTitle: 'Edit of The Band ended',
        isWork: true,
        progress: 0.25,
      ),
    ]);
  });
}

void _endTests() {
  test('an edit and its files stay in the feed as over, each under its own '
      'title', () async {
    final fakes = ActivityFakes();
    final container = fakes.container();
    container.listen(activityFeedProvider, (_, _) {});
    final told = container.read(followedBatchEditsProvider.notifier);
    fakes.sentBatches = [sentBatch('id', album: 'Morning', artist: 'The Band')];
    await container.pump();
    fakes.sentBatches = [];
    for (final (left, title) in [
      (1200, '1,200 files still updating'),
      (1, '1 file still updating'),
    ]) {
      told.set(FollowedBatchEdits(filesLeft: {'id': left}));
      await container.pump();
      final item = container.read(batchEditActivityProvider).single;
      expect(
        (item.id, item.title, item.isWork, item.progress),
        ('batch-edit-files:id', title, true, null),
      );
    }
    told.set(FollowedBatchEdits());
    await container.pump();

    expect(
      [
        for (final item in container.read(activityFeedProvider))
          (item.title, item.cleared),
      ],
      [('Edit of Morning — The Band ended', true), ('Files updated', true)],
    );
  });
}
