import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/batch_edit_follower.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/activity_fakes.dart';

const _count = 5012;

void _largeCountTests() {
  test('every text of the list writes 5012 as 5,012', () async {
    final fakes = ActivityFakes();
    final container = fakes.container()
      ..listen(activityFeedProvider, (_, _) {});
    container
        .read(fakes.overview.notifier)
        .set(
          uploadsInStates({
            UploadItemState.failed: _count,
            UploadItemState.reviewReady: _count,
            UploadItemState.duplicateConflict: _count,
          }),
        );
    fakes.deletions.put([
      deleteJob('op', DeleteJobPhase.running, targets: _count),
    ]);
    fakes.conversions.put([
      for (var i = 0; i < _count; i++) ...[
        conversionJob(i, const ConversionRunning()),
        conversionJob(_count + i, const ConversionFailed(message: 'no')),
      ],
    ]);
    fakes.downloads.put([
      for (var i = 0; i < _count; i++) ...[
        downloadJob('waiting-$i', const Queued()),
        downloadJob('failed-$i', const Failed(message: 'no')),
      ],
    ]);
    container
        .read(followedBatchEditsProvider.notifier)
        .set(
          FollowedBatchEdits(
            filesLeft: {'batch': (name: 'The Band', files: _count)},
          ),
        );
    fakes.conditions
      ..downloadedTracks = _count
      ..offline = true
      ..staleDownloads = _count
      ..edits(pending: _count, conflicted: _count, rejected: _count);
    await container.pump();

    expect(
      {
        for (final item in container.read(activityFeedProvider))
          item.id: item.id == 'offline' ? item.detail : item.title,
      },
      {
        'upload:attention': '5,012 uploads need attention',
        'upload:review': '5,012 uploads ready for review',
        'upload:duplicates': '5,012 uploads are possible duplicates',
        'deletion:op': 'Deleting 5,012 tracks',
        'conversion:active': 'Converting 5,012 tracks',
        'conversion:failed': '5,012 conversions failed',
        'download:active': 'Download paused: 5,012 tracks',
        'download:failed': '5,012 downloads failed',
        'batch-edit-files:batch': '5,012 files of The Band still updating',
        'offline': 'Only the 5,012 downloaded tracks can play',
        'download:stale':
            '5,012 downloaded tracks changed on the server since you '
            'downloaded them (audio, tags, or artwork).',
        'edit:unanswered': '5,012 edits in conflict • 5,012 edits rejected',
        'edit:waiting': '5,012 edits pending',
      },
    );
  });
}

void main() {
  _largeCountTests();
}
