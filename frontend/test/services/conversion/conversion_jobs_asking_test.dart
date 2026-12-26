// When the app asks the server about its conversions: one question at a time
// whatever wants one, waits that grow after a failure, and what the answers
// tell once and never bring back.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';

import '../../helpers/conversion_jobs_harness.dart';

const _s = Duration(seconds: 1);

void main() {
  _oneQuestionTests();
  _waitTests();
  _finishedJobTests();
  _dismissedJobTests();
  _anyOrderTests();
}

void _oneQuestionTests() {
  group('reasons to ask', () {
    testWidgets('two at once make one request', (tester) async {
      final h = jobsHarness();

      await Future.wait([h.notifier.refreshAll(), h.notifier.refreshAll()]);
      expect(h.read, ConversionsRead.loaded);
      await tester.pump(_s * 60);

      expect(h.server.activeSetGets, 1);
      h.close();
    });

    testWidgets('that come while an answer is out make one request after it, '
        'and only that one tells how the read went', (tester) async {
      final h = jobsHarness();
      h.server
        ..holdGets = Completer<void>()
        ..failNextGetsWith.add(500);
      final told = <ConversionsRead>[];
      h.container.listen(conversionsReadProvider, (_, read) => told.add(read));

      final first = h.notifier.refreshAll();
      await tester.pump();
      final later = [h.notifier.refreshAll(), h.notifier.refreshAll()];
      await tester.pump();
      expect(h.server.activeSetGets, 1);
      h.server.holdGets!.complete();
      h.server.holdGets = null;
      await Future.wait([first, ...later]);

      expect(h.server.activeSetGets, 2);
      expect(told, [ConversionsRead.loaded]);
      h.close();
    });

    testWidgets('a new conversion is one, also while a failure waits', (
      tester,
    ) async {
      final h = jobsHarness();
      h.server.failNextGetsWith.add(500);
      await h.notifier.refreshAll();
      expect(h.read, ConversionsRead.failed);

      await h.enqueue();
      await tester.pump();

      expect(h.server.activeSetGets, 2);
      expect(h.read, ConversionsRead.loaded);
      h.close();
    });
  });
}

void _waitTests() {
  group('after a failure', () {
    testWidgets('the next question comes no faster than a normal one, and '
        'later when it fails again', (tester) async {
      final h = jobsHarness();
      h.server.failNextGetsWith.addAll([500, 500, 500, 500]);
      Future<void> expectAsked(int times, {required Duration after}) async {
        await tester.pump(after - const Duration(milliseconds: 1));
        expect(h.server.activeSetGets, times - 1);
        await tester.pump(const Duration(milliseconds: 1));
        expect(h.server.activeSetGets, times);
      }

      await h.notifier.refreshAll();
      await expectAsked(2, after: _s * 3);
      await expectAsked(3, after: _s * 3);

      // 4 s and 8 s, each a fifth shorter or longer.
      await tester.pump(const Duration(milliseconds: 3199));
      expect(h.server.activeSetGets, 3);
      await tester.pump(const Duration(milliseconds: 1601));
      expect(h.server.activeSetGets, 4);
      await tester.pump(const Duration(milliseconds: 4700));
      expect(h.server.activeSetGets, 4);
      await tester.pump(const Duration(milliseconds: 4900));
      expect(h.server.activeSetGets, 5);
      expect(h.read, ConversionsRead.loaded);
      h.close();
    });

    testWidgets('of one lookup of a job that ended, the next question waits '
        'as long', (tester) async {
      final h = jobsHarness();
      h.server.put(jobJson(status: 'running'));
      await h.notifier.refreshAll();
      h.server
        ..setStatus(1, 'done')
        ..failSettleLookupsFor.add(1);
      await tester.pump(_s * 3);
      expect(h.jobs.single.isRunning, isTrue);

      h.server.failSettleLookupsFor.clear();
      await tester.pump(const Duration(milliseconds: 2999));
      expect(h.server.activeSetGets, 2);
      await tester.pump(const Duration(milliseconds: 1));

      expect(h.server.activeSetGets, 3);
      expect(h.jobs.single.isDone, isTrue);
      h.close();
    });
  });
}

/// Counts for [h] how often each job was told as done, by its id.
Map<int, int> _countDone(JobsHarness h) {
  final told = <int, int>{};
  h.container.listen(conversionJobsProvider, (before, now) {
    final wasDone = {
      for (final job in before ?? const <ConversionJob>[])
        if (job.isDone) job.jobId,
    };
    for (final job in now) {
      if (job.isDone && !wasDone.contains(job.jobId)) {
        told.update(job.jobId, (times) => times + 1, ifAbsent: () => 1);
      }
    }
  });
  return told;
}

void _finishedJobTests() {
  testWidgets('a job that finished is told once and starts one library sync, '
      'whatever asks next', (tester) async {
    final h = jobsHarness();
    h.server.put(jobJson(uuidId: 'a', status: 'running'));
    await h.notifier.refreshAll();
    final told = _countDone(h);

    h.server
      ..setStatus(1, 'done')
      ..nextPostResponse = jobJson(jobId: 2, uuidId: 'b');
    await h.enqueue(uuidId: 'b');
    await tester.pump();
    expect(told, {1: 1}, reason: 'the new conversion made it ask');
    expect(h.sync.freshSyncs, 1);

    await Future.wait([h.notifier.refreshAll(), h.notifier.refreshAll()]);
    await tester.pump(_s * 9);
    expect(told, {1: 1});
    expect(h.sync.freshSyncs, 1);
    h.close();
  });
}

void _dismissedJobTests() {
  testWidgets('a job dismissed while an answer that holds it is out does not '
      'come back, even when the dismissal was not saved', (tester) async {
    final h = jobsHarness(dismissed: UnsavedDismissedFailures());
    h.server.put(jobJson(jobId: 5, status: 'failed', errorText: 'nope'));
    await h.notifier.refreshAll();
    expect(h.jobs.single.jobId, 5);

    h.server.holdFailedLookups = Completer<void>();
    final refresh = h.notifier.refreshAll();
    await tester.pump();
    await h.notifier.dismiss(5);
    final again = h.notifier.refreshAll();
    h.server.holdFailedLookups!.complete();
    await Future.wait([refresh, again]);

    expect(h.read, ConversionsRead.loaded);
    expect(h.jobs, isEmpty);
    h.close();
  });
}

void _anyOrderTests() {
  testWidgets('in any order of refreshes, new and finished jobs, failures and '
      'slow answers there is one question at a time, every refresh ends with '
      'an answer and every finished job is told once', (tester) async {
    final random = Random(20);
    final h = jobsHarness();
    final told = _countDone(h);
    final refreshes = <Future<ConversionsRead>>[];
    final finished = <int>{};
    var lastId = 0;
    // Released in time: the client gives up on an answer after 10 s.
    var stepsHeld = 0;

    void release() {
      stepsHeld = 0;
      h.server.holdGets?.complete();
      h.server.holdGets = null;
    }

    for (var step = 0; step < 200; step++) {
      switch (random.nextInt(6)) {
        case 0:
          lastId++;
          h.server.nextPostResponse = jobJson(
            jobId: lastId,
            uuidId: 'u$lastId',
          );
          await h.enqueue(uuidId: 'u$lastId');
        case 1:
          refreshes.add(h.notifier.refreshAll().then((_) => h.read));
        case 2 when finished.length < lastId:
          finished.add(finished.length + 1);
          h.server.setStatus(finished.last, 'done');
        case 3:
          h.server.failNextGetsWith.add(500);
        case 4:
          h.server.holdGets ??= Completer<void>();
        case _:
          release();
      }
      if (h.server.holdGets != null && ++stepsHeld > 3) release();
      await tester.pump(_s * random.nextInt(3));
    }
    release();
    h.server.failNextGetsWith.clear();
    await tester.pump(_s * 40);

    expect(h.server.mostOpenGets, 1);
    expect(
      await Future.wait(refreshes),
      isNot(contains(ConversionsRead.unknown)),
    );
    expect(told, {for (final id in finished) id: 1});
    h.close();
  });
}
