import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/activity_fakes.dart';

void main() {
  _cancelTests();
}

void _cancelTests() {
  test('several waiting jobs are cancelled in one change of the list, and a '
      'job that runs or has ended stays', () {
    final queue = DownloadQueue();
    addTearDown(queue.dispose);
    queue.addAll([
      downloadJob('f', const Queued()),
      downloadJob('e', const Active(progress: 0.5)),
      downloadJob('d', const Queued()),
      downloadJob('c', const Completed(sizeBytes: 1)),
      downloadJob('b', const Failed(message: 'no')),
      downloadJob('a', const Queued()),
    ]);
    var changes = 0;
    queue.addListener(() => changes++);
    queue.cancelQueuedJobs(['a', 'b', 'c', 'e', 'f', 'missing']);
    expect(
      [for (final job in queue.state.jobs) job.uuidId],
      ['e', 'd', 'c', 'b'],
    );
    expect(changes, 1);

    // Nothing left to cancel among them: the list does not change.
    queue.cancelQueuedJobs(['a', 'e', 'f']);
    expect(changes, 1);
  });
}
