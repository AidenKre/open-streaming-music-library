import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';

import '../../helpers/delete_jobs_harness.dart';
import 'deletion_review_harness.dart';

void main() {
  _libraryTests();
  _serverTests();
  _busyCopyTests();
  _deletionTests();
  _pressTests();
  _refreshTests();
  _handOverTests();
}

const _pairChanged =
    'This pair changed while you were reviewing it. Nothing was deleted.';

/// The deletion of the copy a, while the copy k has to remain as it was at the
/// revision 4.
final _oneCopy = requestOf([
  'a',
], mustRemain: const SelectedTrack(uuid: 'k', baseRevision: 4));

/// How the copy that must remain can stand in the library, and whether nothing
/// can be deleted then.
final _copies = <(String, Future<void> Function(DeletionReviewHarness), bool)>[
  ('gone', (h) => h.takeOut(['k']), true),
  ('there at a newer revision', (h) => h.setRevision('k', 5), true),
  ('there at an older revision', (h) => h.setRevision('k', 3), false),
  ('there as it was', (h) => h.setRevision('k', 4), false),
];

void _libraryTests() {
  group('the copy that must remain,', () {
    for (final (name, change, blocks) in _copies) {
      final then = blocks ? 'blocks the deletion' : 'does not block it';

      test('$name when the preview arrives, $then', () async {
        final h = await DeletionReviewHarness.create();
        await change(h);
        final review = await h.openReady(_oneCopy);
        expect(review.state.problem, blocks ? _pairChanged : isNull);
        expect(review.state.canDelete, !blocks);
      });

      test('$name after a sync that named no track, $then', () async {
        final h = await DeletionReviewHarness.create();
        final review = await h.openReady(_oneCopy);
        expect(review.state.canDelete, isTrue);
        await change(h);
        h.endSync();
        if (blocks) {
          await review.shows((it) => it.problem == _pairChanged);
          review.commands.pressDelete();
        }
        await h.deletions.pump();
        expect(review.state.canDelete, !blocks);
        expect(await h.sent(), isEmpty);
      });

      test('$name at the press, $then', () async {
        final h = await DeletionReviewHarness.create();
        final review = await h.openReady(_oneCopy);
        await change(h);
        expect(review.state.canDelete, isTrue);
        review.commands.pressDelete();
        final after = await review.sent();
        expect(after.isOpen, blocks);
        expect(after.problem, blocks ? _pairChanged : isNull);
        expect(await h.sent(), hasLength(blocks ? 0 : 1));
      });
    }

    test('that cannot be looked up blocks the deletion', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(_oneCopy);
      h.reads.areTracksByIdFailing = true;
      review.commands.pressDelete();
      final after = await review.sent();
      expect(
        after.error,
        "Couldn't check the other copy in the library on this device. "
        'Nothing was deleted.',
      );
      expect(after.offersNewReview, isTrue);
      expect((after.isOpen, after.canDelete), (true, false));
      expect(await h.sent(), isEmpty);
    });
  });
}

const _busyCopy =
    'The server is working on the other copy. Nothing was deleted. Try again '
    'later.';

const _noFile =
    "The server can't find or read the file of the other copy. Nothing was "
    'deleted.';

/// What the server can say of the copy that must remain, and why nothing can be
/// deleted then.
final _answers = <(String, Map<String, dynamic> Function(int sent), String?)>[
  (
    'is deleted already',
    (sent) => previewTargetJson('k', sent, revision: 5, alreadyDeleted: true),
    _pairChanged,
  ),
  (
    'is unknown',
    (sent) => previewTargetJson('k', sent, unknown: true),
    _pairChanged,
  ),
  (
    'has changed',
    (sent) => previewTargetJson('k', sent, revision: 9),
    _pairChanged,
  ),
  (
    'is being worked on, as by a deletion of another device',
    (sent) => previewTargetJson('k', sent, busy: true),
    _busyCopy,
  ),
  (
    'has no file',
    (sent) => previewTargetJson('k', sent, missingMaster: true),
    _noFile,
  ),
  ('is there', (sent) => previewTargetJson('k', sent), null),
];

void _serverTests() {
  group('the server says that the copy that must remain', () {
    for (final (name, answer, problem) in _answers) {
      test('$name: what the review then says', () async {
        final h = await DeletionReviewHarness.create();
        h.serverSays({'k': answer});
        final review = await h.openReady(_oneCopy);
        expect(review.state.problem, problem);
        expect(review.state.canDelete, problem == null);
        expect(review.state.ids, ['a']);
      });

      test('$name: what the press then does', () async {
        final h = await DeletionReviewHarness.create();
        final review = await h.openReady(_oneCopy);
        h.serverSays({'k': answer});
        review.commands.pressDelete();
        final after = await review.sent();
        expect((after.isOpen, after.problem), (problem != null, problem));
        expect(await h.sent(), hasLength(problem == null ? 1 : 0));
      });
    }
  });

  test('nothing is deleted when the server cannot be asked about the other '
      'copy at the press', () async {
    final h = await DeletionReviewHarness.create();
    final review = await h.openReady(_oneCopy);
    h.deletions.api.onPreview = (_) => Future.error(Exception('no route'));
    review.commands.pressDelete();
    final after = await review.sent();
    expect(after.error, "Couldn't reach the server. Nothing was deleted.");
    expect((after.isOpen, after.offersNewReview), (true, true));
    expect(await h.sent(), isEmpty);
  });
}

void _busyCopyTests() {
  group('a copy that the server works on', () {
    test('is no pair that changed unless it changed in the library', () async {
      final h = await DeletionReviewHarness.create();
      h.serverSays({
        for (final uuid in ['k', 'b'])
          uuid: (sent) => previewTargetJson(uuid, sent, busy: true),
      });
      await h.setRevision('b', 9);

      final asItWas = await h.openReady(_oneCopy);
      final changed = await h.openReady(
        requestOf([
          'c',
        ], mustRemain: const SelectedTrack(uuid: 'b', baseRevision: 3)),
      );

      expect(asItWas.state.problem, _busyCopy);
      expect(changed.state.problem, _pairChanged);
    });
  });
}

typedef _Answer = Future<DeletionJobDto> Function(String op);

DeletionJobDto _job(String op, String status, String item, {String? error}) =>
    DeletionJobDto.fromJson(
      deletionJobJson(op, [
        deletionItemJson('k', baseRevision: 4, status: item, error: error),
      ], status: status),
    );

/// How a deletion of the copy that must remain can stand, and whether that
/// blocks the deletion of the other one.
final _deletions = <(String, _Answer, bool)>[
  ('has no answer', (_) => Completer<DeletionJobDto>().future, true),
  ('runs', (op) async => _job(op, 'running', 'running'), true),
  ('deleted it', (op) async => _job(op, 'succeeded', 'deleted'), true),
  (
    'found it deleted',
    (op) async => _job(op, 'succeeded', 'already_deleted'),
    true,
  ),
  (
    'was refused',
    (_) => Future.error(apiError(409, 'refused', retryable: false)),
    false,
  ),
  (
    'left it, as it had changed',
    (op) async => _job(op, 'failed', 'conflict'),
    false,
  ),
  (
    'could not delete it',
    (op) async => _job(op, 'failed', 'failed', error: 'rename'),
    false,
  ),
];

void _deletionTests() {
  group('a deletion of the copy that must remain that', () {
    for (final (name, answer, blocks) in _deletions) {
      test('$name ${blocks ? 'blocks' : 'does not block'} that of the '
          'other', () async {
        final h = await DeletionReviewHarness.create();
        final review = await h.openReady(_oneCopy);
        h.deletions.api.onCreateJob = (_) => answer('op-1');
        await h.deletions.submitAll([('k', 4)]);
        expect(
          (review.state.problem, review.state.canDelete),
          (_pairChanged, false),
          reason: 'it is on its way',
        );
        await h.deletions.pump();

        expect(review.state.problem, blocks ? _pairChanged : isNull);
        expect(review.state.canDelete, !blocks);
        review.commands.pressDelete();
        expect(review.state.isSending, !blocks);
      });
    }
  });
}

void _pressTests() {
  test('a deletion of the copy that must remain that starts during the press '
      'stops that of the other', () async {
    final h = await DeletionReviewHarness.create();
    final review = await h.openReady(_oneCopy);
    final gate = Completer<void>();
    h.reads.tracksByIdGate = gate.future;
    review.commands.pressDelete();
    await h.deletions.submitAll([('k', 4)]);
    gate.complete();

    final after = await review.sent();
    expect((after.isOpen, after.problem), (true, _pairChanged));
    expect(await h.sent(), [
      bodyOf([('k', 4)]),
    ]);
  });
}

void _refreshTests() {
  test('a review of one copy offers no refresh, and one that changed is a '
      'pair that changed', () async {
    final h = await DeletionReviewHarness.create();
    h.serverSays({'a': (sent) => previewTargetJson('a', sent, revision: 9)});
    final review = await h.openReady(_oneCopy);
    final track = review.state.tracks.single;
    expect((track.isBlocking, track.offersRefresh), (true, false));
    expect(track.verdict, 'This track changed since you selected it.');
    expect(review.state.problem, _pairChanged);

    review.commands
      ..pressRefresh('a')
      ..pressDelete();
    await h.deletions.pump();
    expect(h.previews, ['preview a', 'preview k']);
    expect(await h.sent(), isEmpty);
  });

  test('a copy that the server works on is no pair that changed, and no '
      'refresh is named', () async {
    final h = await DeletionReviewHarness.create();
    h.serverSays({'a': (sent) => previewTargetJson('a', sent, busy: true)});
    final review = await h.openReady(_oneCopy);
    expect(review.state.problem, "This track can't be deleted as it is.");
    expect(review.state.canDelete, isFalse);
  });
}

void _handOverTests() {
  group('when the other one is handed over, the copy that must remain', () {
    test('goes to the server with the deletion', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(_oneCopy);
      review.commands.pressDelete();
      await review.sent();
      expect(await h.sent(), [
        bodyOf([('a', 5)], mustRemain: 'k'),
      ]);
    });

    test('stops it while its own deletion has no answer that only the '
        'database knows', () async {
      final h = await DeletionReviewHarness.create();
      h.deletions.api.onCreateJob = (_) => Completer<DeletionJobDto>().future;
      final before = h.deletions.build();
      final preview = await before.preview(const [DeletionCandidate('k', 4)]);
      await before.submit(preview, confirmedCount: 1);
      await before.quiesce();
      expect(h.deletions.manager.jobs.value, isEmpty);

      final review = await h.openReady(_oneCopy);
      final sentBefore = h.deletions.api.createBodies.length;
      review.commands.pressDelete();
      final refused = await review.sent();
      expect(refused.problem, _pairChanged);
      expect(refused.isOpen, isTrue);
      expect(refused.ids, ['a']);
      expect(h.deletions.api.createBodies, hasLength(sentBefore));
      expect(h.toasts, isEmpty);
    });
  });
}
