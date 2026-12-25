import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/services/feature_providers.dart';

import '../../helpers/delete_jobs_harness.dart';
import 'deletion_review_harness.dart';

void main() {
  _handedOverTests();
  _refusedTests();
  _changedOnThePressTests();
}

void _handedOverTests() {
  group('the deletion', () {
    test('carries the tracks and revisions on screen and their number, and a '
        'toast leads to it', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a', 'b']));
      review.commands
        ..typeNumber('3')
        ..pressDelete();
      await review.shows((it) => !it.isOpen);

      expect(await h.sent(), [
        bodyOf([('c', 7), ('a', 5), ('b', 3)]),
      ]);
      expect(h.deletions.manager.jobs.value.keys, ['op-1']);
      final toast = h.toasts.single;
      expect(toast.message, 'Deleting 3 tracks from the server.');
      expect(toast.action!.label, 'Deletion history');
      toast.action!.onPressed();
      expect(h.destinations, [const OpenDeletionJobs()]);
    });

    test('is sent once for two presses, and nothing closes or changes the '
        'review meanwhile', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a']));
      review.commands.typeNumber('2');
      final gate = Completer<void>();
      h.reads.tracksByIdGate = gate.future;
      review.commands
        ..pressDelete()
        ..pressDelete()
        ..pressCancel()
        ..pressRemove('a')
        ..typeNumber('1');
      final sending = review.state;
      expect((sending.isOpen, sending.isSending), (true, true));
      expect((sending.canDelete, sending.typedNumber), (false, '2'));
      expect(sending.ids, ['c', 'a']);

      gate.complete();
      await review.shows((it) => !it.isOpen);
      review.commands.pressDelete();
      expect(await h.sent(), [
        bodyOf([('c', 7), ('a', 5)]),
      ]);
      expect(h.toasts, hasLength(1));
    });

    test('that is still under way when the panel is gone is told all the '
        'same', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['a']));
      final gate = Completer<void>();
      h.reads.tracksByIdGate = gate.future;
      review.commands.pressDelete();
      review.leaveScreen();
      await h.container.pump();

      gate.complete();
      while (h.toasts.isEmpty) {
        await h.deletions.pump();
      }
      expect(h.toasts.single.message, 'Deleting 1 track from the server.');
      expect(await h.sent(), hasLength(1));
    });
  });
}

/// Without `server_delete`, as after the operator turned it off.
const _switchedOff = AdvertisedFeature(
  LibraryToolsFeature(version: 1, serverDelete: false, duplicateReview: false),
  fromCache: false,
);

void _refusedTests() {
  group('nothing is sent', () {
    for (final (name, change, message) in [
      (
        'when deletion was turned off since the preview',
        (DeletionReviewHarness h) => h.deletions.feature = _switchedOff,
        'Server deletion is turned off on this server. Nothing was deleted.',
      ),
      (
        'when the connection went since the preview',
        (DeletionReviewHarness h) => h.deletions.offline = true,
        "You're offline. Nothing was deleted.",
      ),
    ]) {
      test('$name, and the review says why', () async {
        final h = await DeletionReviewHarness.create();
        final review = await h.openReady(requestOf(['a']));
        change(h);
        review.commands.pressDelete();
        final refused = await review.sent();
        expect((refused.isOpen, refused.error), (true, message));
        expect(refused.offersNewReview, isTrue);
        expect(await h.sent(), isEmpty);
        expect(h.toasts, isEmpty);
      });
    }

    test('when this device cannot start it, and the review stays with its '
        'preview', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a']));
      review.commands.typeNumber('2');
      await h.db.customStatement('DROP TABLE durable_submissions');
      review.commands.pressDelete();
      final refused = await review.sent();
      expect(
        refused.problem,
        "This device couldn't start the deletion. Nothing was sent.",
      );
      expect(refused.isOpen, isTrue);
      expect(refused.ids, ['c', 'a']);
      expect((refused.typedNumber, refused.canDelete), ('2', true));
      expect(h.deletions.api.createBodies, isEmpty);
      expect(h.toasts, isEmpty);
    });

    test('while an earlier deletion of a listed track has no answer', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a']));
      review.commands.typeNumber('2');
      final answer = Completer<DeletionJobDto>();
      final accept = h.deletions.api.onCreateJob;
      h.deletions.api.onCreateJob = (_) => answer.future;
      await h.deletions.submitAll([('a', 5)]);

      const waiting =
          'An earlier deletion of some of these tracks is still waiting for '
          "the server's answer. They can't be sent again until it's known.";
      expect(review.state.problem, waiting);
      expect(review.state.canDelete, isFalse);
      review.commands.pressDelete();
      expect(review.state.isSending, isFalse);

      while (h.deletions.api.createBodies.isEmpty) {
        await h.deletions.pump();
      }
      answer.completeError(apiError(409, 'refused', retryable: false));
      h.deletions.api.onCreateJob = accept;
      final free = await review.shows((it) => it.problem == null);
      expect((free.typedNumber, free.canDelete), ('2', true));
      expect(h.deletions.api.createBodies, hasLength(1));
    });

    test('for a deletion without an answer that only the database knows, and '
        'the preview stays', () async {
      final h = await DeletionReviewHarness.create();
      h.deletions.api.onCreateJob = (_) => Completer<DeletionJobDto>().future;
      final before = h.deletions.build();
      final preview = await before.preview(const [DeletionCandidate('a', 5)]);
      await before.submit(preview, confirmedCount: 1);
      await before.quiesce();
      expect(h.deletions.manager.jobs.value, isEmpty);

      final review = await h.openReady(requestOf(['a']));
      final sentBefore = h.deletions.api.createBodies.length;
      review.commands.pressDelete();
      final refused = await review.sent();
      expect(refused.problem, startsWith('An earlier deletion of some'));
      expect(refused.isOpen, isTrue);
      expect(refused.ids, ['a']);
      expect(h.deletions.api.createBodies, hasLength(sentBefore));
      expect(h.toasts, isEmpty);
    });
  });
}

/// What arrives after the last frame, or while the press is being carried out.
void _changedOnThePressTests() {
  group('between the last frame and the deletion', () {
    test('a sync that deleted a listed track stops it', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['a']));
      final gate = Completer<void>();
      h.reads.tracksByIdGate = gate.future;
      review.commands.pressDelete();
      h.endSync(deleted: {'a'});
      expect(review.state.isOpen, isTrue);
      gate.complete();
      final stopped = await review.sent();
      expect(
        stopped.error,
        'The library changed. Review the selection again before deleting.',
      );
      expect(await h.sent(), isEmpty);
    });

    test('a newer version of a listed track in the library stops it', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['a']));
      await h.setRevision('a', 6);
      review.commands.pressDelete();
      final stopped = await review.sent();
      expect(stopped.offersNewReview, isTrue);
      expect(await h.sent(), isEmpty);
    });

    test('an earlier deletion that has no answer yet stops it', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['a']));
      final gate = Completer<void>();
      h.reads.tracksByIdGate = gate.future;
      review.commands.pressDelete();
      h.deletions.api.onCreateJob = (_) => Completer<DeletionJobDto>().future;
      await h.deletions.submitAll([('a', 5)]);
      expect(h.deletions.job('op-1')!.phase, DeleteJobPhase.submitting);
      gate.complete();
      final stopped = await review.sent();
      expect(stopped.problem, startsWith('An earlier deletion of some'));
      expect(stopped.isOpen, isTrue);
      expect(h.deletions.manager.jobs.value.keys, ['op-1']);
      expect(h.toasts, isEmpty);
    });
  });
}
