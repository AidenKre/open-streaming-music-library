import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/services/download/download_queue.dart';

import '../../helpers/download_job.dart';

void main() {
  late DownloadQueue queue;
  late int notifyCount;

  setUp(() {
    queue = DownloadQueue();
    notifyCount = 0;
    queue.addListener(() => notifyCount++);
  });

  tearDown(() => queue.dispose());

  test('starts empty', () {
    expect(queue.state.jobs, isEmpty);
    expect(queue.state.jobs, isEmpty);
    expect(queue.findFirstQueuedIndex(), -1);
  });

  test('addAll appends jobs and notifies once', () {
    queue.addAll([trackJob('a'), trackJob('b')]);
    expect(queue.state.jobs.map((j) => j.uuidId), ['a', 'b']);
    expect(notifyCount, 1);
  });

  test('addAll of an empty list is a no-op (no notification)', () {
    queue.addAll(const []);
    expect(notifyCount, 0);
    expect(queue.state.jobs, isEmpty);
  });

  test('markJob replaces in place and notifies', () {
    queue.addAll([trackJob('a'), trackJob('b')]);
    final before = notifyCount;
    queue.markJob(0, trackJob('a', status: const Active(progress: 0.5)));
    expect(queue.jobAt(0).isActive, isTrue);
    expect(notifyCount, before + 1);
  });

  test('markJobByUuid no-ops when uuid is missing', () {
    queue.addAll([trackJob('a')]);
    final before = notifyCount;
    queue.markJobByUuid('missing', (j) => j.withStatus(const Active()));
    expect(notifyCount, before);
  });

  test('findFirstQueuedIndex skips active/completed entries', () {
    queue.addAll([
      trackJob('a', status: const Active()),
      trackJob('b', status: const Completed(sizeBytes: 100)),
      trackJob('c'),
    ]);
    expect(queue.findFirstQueuedIndex(), 2);
  });

  test('clearFinished drops completed + failed, keeps queued + active', () {
    queue.addAll([
      trackJob('a', status: const Completed(sizeBytes: 1)),
      trackJob('b', status: const Active(progress: 0.1)),
      trackJob('c', status: const Failed(message: 'x')),
      trackJob('d'),
    ]);
    queue.clearFinished();
    expect(queue.state.jobs.map((j) => j.uuidId), ['b', 'd']);
  });

  test('cancelQueued removes a queued job', () {
    queue.addAll([trackJob('a'), trackJob('b')]);
    queue.cancelQueued('a');
    expect(queue.state.jobs.map((j) => j.uuidId), ['b']);
  });

  test('cancelQueued is a no-op for active jobs (intentional)', () {
    queue.addAll([trackJob('a', status: const Active())]);
    final before = notifyCount;
    queue.cancelQueued('a');
    expect(queue.state.jobs.length, 1);
    expect(notifyCount, before);
  });

  test('clearAll empties the queue and notifies', () {
    queue.addAll([trackJob('a'), trackJob('b')]);
    final before = notifyCount;
    queue.clearAll();
    expect(queue.state.jobs, isEmpty);
    expect(notifyCount, before + 1);
  });
}
