import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/library_permission_text.dart';
import 'package:frontend/models/track_selection.dart';

import '../../helpers/delete_jobs_harness.dart';
import 'deletion_review_harness.dart';

void main() {
  _numberTests();
  _trackTests();
  _previewTests();
  _syncTests();
  _closingTests();
  _listenerTests();
}

void _listenerTests() {
  test('who asked for the review is told what is left after each track that is '
      'taken out or refreshed, and of nothing else', () async {
    final h = await DeletionReviewHarness.create();
    h.serverSays({'a': (sent) => previewTargetJson('a', sent, revision: 9)});
    final told = <List<(String, int)>>[];
    final review = await h.openReady(
      requestOf(
        ['c', 'a', 'b'],
        onSelectionChanged: (selection) => told.add([
          for (final it in selection.entries) (it.uuid, it.baseRevision),
        ]),
      ),
    );
    review.commands
      ..pressRefresh('c')
      ..pressRemove('k');
    expect(told, isEmpty);

    review.commands.pressRefresh('a');
    expect(told, [
      [('c', 7), ('a', 9), ('b', 3)],
    ]);
    await review.shows((it) => it.asksForNumber);
    review.commands
      ..pressRemove('c')
      ..pressRemove('b')
      ..pressRemove('a')
      ..pressRemove('a');

    expect(told.skip(1), [
      [('a', 9), ('b', 3)],
      [('a', 9)],
      isEmpty,
    ]);
    expect(review.state.isOpen, isFalse);
  });
}

void _numberTests() {
  group('the number', () {
    test('of several tracks has to be typed, and again after one was '
        'removed', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a', 'b']));
      expect(review.state.asksForNumber, isTrue);

      for (final (typed, isRight, isWrong) in [
        ('', false, false),
        ('2', false, true),
        ('30', false, true),
        ('3', true, false),
      ]) {
        review.commands.typeNumber(typed);
        expect(
          (review.state.canDelete, review.state.isNumberWrong),
          (isRight, isWrong),
          reason: '"$typed"',
        );
        if (!isRight) review.commands.pressDelete();
      }

      review.commands.pressRemove('a');
      final fewer = await review.shows((it) => it.status is ReadyStatus);
      expect(fewer.ids, ['c', 'b']);
      expect(fewer.count, 2);
      expect((fewer.typedNumber, fewer.canDelete), ('', false));
      review.commands.typeNumber('3');
      expect(review.state.canDelete, isFalse);
      review.commands.typeNumber('2');
      expect(review.state.canDelete, isTrue);
      expect(await h.sent(), isEmpty);
    });

    test('is not called wrong while it can still become right', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(
        requestOf([for (var n = 0; n < 12; n++) 't$n']),
      );
      review.commands.typeNumber('1');
      expect(review.state.isNumberWrong, isFalse);
      expect(review.state.canDelete, isFalse);
      review.commands.typeNumber('2');
      expect(review.state.isNumberWrong, isTrue);
    });

    test('of one track is not asked for', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['a']));
      expect(review.state.asksForNumber, isFalse);
      expect(review.state.canDelete, isTrue);
    });
  });
}

void _trackTests() {
  group('a track', () {
    test('has its length from the library, and its size and verdict from the '
        'server', () async {
      final h = await DeletionReviewHarness.create();
      h.serverSays({
        'c': (sent) => previewTargetJson('c', sent)..['master_size'] = 24100000,
        'a': (sent) => previewTargetJson('a', sent, missingMaster: true),
        'gone': (sent) => previewTargetJson('gone', sent, fileUnchecked: true),
      });
      final review = await h.openReady(
        requestOf(
          ['c', 'a', 'gone'],
          details: {
            'a': ['MP3'],
          },
        ),
      );
      expect(
        [
          for (final it in review.state.tracks)
            (it.title, it.length, it.details.join(), it.bytes, it.verdict),
        ],
        [
          (
            'Title c',
            const Duration(minutes: 3, seconds: 21),
            '',
            24100000,
            'Ready to delete.',
          ),
          (
            'Title a',
            const Duration(minutes: 2, seconds: 43),
            'MP3',
            null,
            'Remove missing-file catalog entry: the file is already gone from '
                'the server, so only the catalog entry will be deleted.',
          ),
          (
            'Title gone',
            null,
            '',
            null,
            "The server can't check this file, so it may refuse to delete it.",
          ),
        ],
      );
      expect(review.state.tracks.any((it) => it.isBlocking), isFalse);
      expect(review.state.problem, isNull);
    });

    test('that changed on the server blocks all until the server\'s version '
        'is taken over or it is removed', () async {
      final h = await DeletionReviewHarness.create();
      h.serverSays({'a': (sent) => previewTargetJson('a', sent, revision: 9)});
      final review = await h.openReady(requestOf(['c', 'a']));
      final [ready, changed] = review.state.tracks;
      expect((ready.isBlocking, ready.offersRefresh), (false, false));
      expect((changed.isBlocking, changed.offersRefresh), (true, true));
      expect(
        review.state.problem,
        "Some tracks can't be deleted as they are: refresh or remove them "
        'first.',
      );
      expect(review.state.asksForNumber, isFalse);
      review.commands
        ..typeNumber('2')
        ..pressRefresh('c')
        ..pressDelete();
      expect(h.previews, ['preview c,a']);

      review.commands.pressRefresh('a');
      await review.shows((it) => it.asksForNumber);
      review.commands
        ..typeNumber('2')
        ..pressDelete();
      await review.shows((it) => !it.isOpen);
      expect(await h.sent(), [
        bodyOf([('c', 7), ('a', 9)]),
      ]);
    });

    test('is named with its artist and album while another one of the review '
        'has the same title', () async {
      final h = await DeletionReviewHarness.create();
      h.serverSays({
        for (final (uuid, album) in const [('a', 'Air'), ('b', 'Tide')])
          uuid: (sent) => previewTargetJson(uuid, sent)
            ..['title'] = 'Intro'
            ..['album'] = album,
      });
      final review = await h.openReady(requestOf(['a', 'b', 'c']));
      List<String> lines() => [
        for (final it in review.state.tracks) it.details.join(),
      ];
      expect(lines(), ['Artist · Air', 'Artist · Tide', '']);

      review.commands.pressRemove('a');
      await review.shows((it) => it.count == 2 && it.canDelete == false);
      expect(review.state.tracks.map((it) => it.id), ['b', 'c']);
      expect(lines(), ['', '']);
    });

    test('without a title anywhere is called unknown, and one that only the '
        'library knows has that title', () async {
      final h = await DeletionReviewHarness.create();
      h.serverSays({
        for (final uuid in ['a', 'x'])
          uuid: (sent) => previewTargetJson(uuid, sent, unknown: true),
      });
      final review = await h.openReady(requestOf(['a', 'x']));
      expect(review.state.tracks.map((it) => it.title), [
        'Track a',
        'Unknown track',
      ]);
    });
  });
}

void _previewTests() {
  group('a preview', () {
    test('that arrives late for an earlier list is ignored', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a', 'b']));
      final answers = <Completer<DeletionPreviewDto>>[];
      final asked = <List<DeletionTargetDto>>[];
      h.deletions.api.onPreview = (targets) {
        asked.add(targets);
        return (answers..add(Completer())).last.future;
      };
      Future<void> untilAsked(int count) async {
        while (asked.length < count) {
          await h.deletions.pump();
        }
      }

      review.commands.pressRemove('a');
      expect(review.state.status, isA<LoadingStatus>());
      expect(review.state.ids, ['c', 'b']);
      expect(review.state.tracks.map((it) => it.verdict), [null, null]);
      await untilAsked(1);
      review.commands.pressRemove('b');
      await untilAsked(2);

      answers.first.complete(DeletionReviewHarness.previewOf(asked.first));
      await h.deletions.pump();
      expect(review.state.status, isA<LoadingStatus>());
      expect(review.state.canDelete, isFalse);

      answers.last.complete(DeletionReviewHarness.previewOf(asked.last));
      await review.shows((it) => it.canDelete);
      review.commands.pressDelete();
      await review.shows((it) => !it.isOpen);
      expect(await h.sent(), [
        bodyOf([('c', 7)]),
      ]);
    });

    test('that failed says why and is asked for again', () async {
      final h = await DeletionReviewHarness.create();
      for (final (error, message) in [
        (
          apiError(403, 'library_delete_disabled'),
          'Server deletion has been turned off on this server. Nothing was '
              'deleted.',
        ),
        (
          apiError(503, 'internal'),
          "The server couldn't check these tracks. Nothing was deleted.",
        ),
        (
          const FormatException('x'),
          'The server sent an unexpected answer. Nothing was deleted.',
        ),
        (
          const LibraryToolsNotConnected(),
          "Couldn't reach the server. Nothing was deleted.",
        ),
      ]) {
        final review = h.open(
          requestOf(
            ['a'],
            details: {
              'a': [message],
            },
          ),
        );
        h.deletions.api.onPreview = (_) => Future.error(error);
        final failed = await review.shows((it) => it.error != null);
        expect(failed.error, message);
        expect((failed.offersNewReview, failed.canDelete), (true, false));

        h.serverSays({});
        review.commands.pressReviewAgain();
        expect(review.state.status, isA<LoadingStatus>());
        expect((await review.shows((it) => it.canDelete)).ids, ['a']);
      }
    });

    test('offline is not asked for, and the review says so', () async {
      final h = await DeletionReviewHarness.create();
      h.deletions.offline = true;
      final review = h.open(requestOf(['a']));
      final failed = await review.shows((it) => it.error != null);
      expect((failed.error, failed.offersNewReview), ("You're offline.", true));
      expect(h.previews, isEmpty);
    });

    test('is asked for up to 100 tracks and for no more', () async {
      final h = await DeletionReviewHarness.create();
      final tracks = [for (var n = 0; n < 101; n++) 't$n'];
      final review = h.open(requestOf(tracks));
      expect(
        review.state.error,
        'You can delete up to 100 tracks at a time. Select fewer and delete '
        'them in batches.',
      );
      expect(review.state.offersNewReview, isFalse);
      review.commands
        ..typeNumber('101')
        ..pressReviewAgain()
        ..pressDelete();
      await h.deletions.pump();
      expect(h.deletions.api.calls, isEmpty);

      final most = await h.openReady(requestOf(tracks.sublist(1)));
      expect(most.state.count, 100);
    });
  });
}

void _syncTests() {
  group('a finished sync', () {
    for (final (name, change) in [
      (
        'deleted a listed track',
        (DeletionReviewHarness h) async => h.endSync(deleted: {'z', 'a'}),
      ),
      (
        'brought a newer version of a listed track',
        (DeletionReviewHarness h) async {
          h.serverSays({
            'a': (sent) => previewTargetJson('a', sent, revision: 6),
          });
          await h.setRevision('a', 6);
          h.endSync();
        },
      ),
    ]) {
      test('that $name drops the preview and the number', () async {
        final h = await DeletionReviewHarness.create();
        final review = await h.openReady(requestOf(['c', 'a']));
        review.commands.typeNumber('2');

        await change(h);
        final dropped = await review.shows((it) => it.error != null);
        expect(
          dropped.error,
          'The library changed. Review the selection again before deleting.',
        );
        expect(dropped.ids, isEmpty);
        expect(dropped.offersNewReview, isTrue);
        expect((dropped.typedNumber, dropped.canDelete), ('', false));
        review.commands.pressDelete();

        review.commands.pressReviewAgain();
        final again = await review.shows((it) => it.status is ReadyStatus);
        expect((again.typedNumber, again.canDelete), ('', false));
        expect(h.previews, ['preview c,a', 'preview c,a']);
        expect(await h.sent(), isEmpty);
      });
    }

    test('that touched no listed track leaves the review as it is, and one '
        'that comes while the server is asked drops the answer', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a']));
      review.commands.typeNumber('2');
      await h.setRevision('b', 8);
      h.endSync(deleted: {'z'});
      await h.deletions.pump();
      expect((review.state.typedNumber, review.state.canDelete), ('2', true));

      final answer = Completer<DeletionPreviewDto>();
      h.deletions.api.onPreview = (_) => answer.future;
      review.commands.pressRemove('c');
      await h.deletions.pump();
      h.endSync(deleted: {'a'});
      answer.complete(
        DeletionPreviewDto.fromJson({
          'targets': [previewTargetJson('a', 5)],
        }),
      );
      await h.deletions.pump();
      expect(review.state.offersNewReview, isTrue);
    });
  });
}

void _closingTests() {
  group('the review', () {
    test('closes with its last track, and sends nothing', () async {
      final h = await DeletionReviewHarness.create();
      final review = await h.openReady(requestOf(['c', 'a']));
      review.commands.pressRemove('c');
      await review.shows((it) => it.canDelete);
      review.commands
        ..pressRemove('a')
        ..pressDelete()
        ..pressReviewAgain();
      expect((review.state.isOpen, review.state.canDelete), (false, false));
      expect(await h.sent(), isEmpty);
      expect(h.toasts, isEmpty);
    });

    test('of one track closes when that is taken out, and stays as it was '
        'otherwise', () async {
      final h = await DeletionReviewHarness.create();
      final request = requestOf(['a']);
      final review = await h.openReady(request);
      final counts = <int>[];
      h.container.listen(
        deletionReviewStateProvider(request),
        (_, state) => counts.add(state.count),
      );
      review.commands.pressRemove('a');
      await h.container.pump();
      expect(review.state.isOpen, isFalse);
      expect(review.state.ids, ['a']);
      expect(counts, [1]);
    });

    test('that is cancelled sends nothing, and ignores its preview', () async {
      final h = await DeletionReviewHarness.create();
      final ready = await h.openReady(requestOf(['a']));
      ready.commands
        ..pressCancel()
        ..pressDelete();
      expect((ready.state.isOpen, ready.state.canDelete), (false, false));

      final loading = h.open(requestOf(['c']))..commands.pressCancel();
      final closed = loading.state;
      await h.deletions.pump();
      expect(loading.state, closed);
      expect(closed.isOpen, isFalse);
      expect(await h.sent(), isEmpty);
    });

    test('of a sign-in that ended follows nothing any more', () async {
      final h = await DeletionReviewHarness.create();
      final answer = Completer<DeletionPreviewDto>();
      final errors = <FlutterErrorDetails>[];
      final report = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = report);
      final remaining = requestOf([
        'a',
      ], mustRemain: const SelectedTrack(uuid: 'k', baseRevision: 4));
      await h.openReady(remaining);
      h.deletions.api.onPreview = (_) => answer.future;
      final waiting = h.open(requestOf(['b']));
      await h.deletions.pump();
      expect(waiting.state.status, isA<LoadingStatus>());
      h.container.dispose();
      answer.complete(
        DeletionPreviewDto.fromJson({
          'targets': [previewTargetJson('b', 3)],
        }),
      );
      // An open review would show that its other copy is being deleted.
      h.serverSays({});
      await h.deletions.submitAll([('k', 4)]);
      await h.deletions.pump();
      expect(errors, isEmpty);
    });

    test('names a file that the server may not read', () async {
      final h = await DeletionReviewHarness.create();
      h.serverSays({
        'a': (sent) =>
            previewTargetJson('a', sent, fileUnchecked: true)
              ..['master_error'] = libraryPermissionDeniedCode,
      });
      final review = await h.openReady(requestOf(['a']));
      expect(review.state.tracks.single.verdict, libraryPermissionText);
      expect(review.state.canDelete, isTrue);
    });
  });
}
