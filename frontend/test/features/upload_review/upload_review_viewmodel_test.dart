// Which files the review has, where it is in them, and what it shows in place
// of them.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/providers.dart'
    show TrackSyncState, libraryTrackProvider;
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_recents_pager.dart' show track;
import '../../helpers/fake_uploads_api.dart' show apiError;
import 'upload_review_harness.dart';

void main() {
  _startTests();
  _moveTests();
  _newFileTests();
  _importedTests();
  _statusTests();
  _severalBatchTests();
  _reconnectTests();
}

void _startTests() {
  test('the files of all batches are one list, which starts at the file that '
      'was asked for', () async {
    final h = UploadReviewHarness(
      opened: OpenUploadReview(
        batchUuid: 'b-2',
        startAt: 'u1',
        moreBatches: const ['b-1', 'b-2'],
      ),
    );
    h.review.snapByBatch.addAll({
      'b-1': [file('u2'), file('u1')],
      'b-2': [file('u3', batch: 'b-2')],
    });
    h.open();
    expect(h.state.status, const LoadingStatus());
    expect(h.state.positionText, isNull);

    final state = await h.showsFile('u1');
    expect(h.review.calls.take(2), ['snapshot b-2', 'snapshot b-1']);
    expect(state.status, const ReadyStatus());
    expect(state.positionText, 'File 3 of 3');
    expect((state.canGoBack, state.canGoOn), (true, false));
    expect(state.file!.name, 'u1.flac');
    expect((state.stored['title'], state.stored['year']), ('Old u1', 1999));
    expect(state.tags.first.key, 'title');
    expect(h.watchedBatches, [
      ['b-2', 'b-1'],
    ]);
  });

  test('a file to start at that is gone leaves the first one, and says '
      'so', () async {
    final h = UploadReviewHarness(
      files: [file('u2'), file('u1')],
      opened: OpenUploadReview(batchUuid: 'b-1', startAt: 'gone'),
    );
    final state = await h.opens();
    expect(h.fileOnScreen, 'u2');
    expect(state.notice, 'That file is no longer waiting for review.');
    h.commands.dismissNotice();
    expect(h.state.notice, isNull);
  });
}

void _moveTests() {
  test(
    'next and previous go one file at a time and stop at the ends',
    () async {
      final h = UploadReviewHarness(
        files: [file('u3'), file('u2'), file('u1')],
      );
      await h.opens();
      h.commands.pressPrevious();
      h.commands.pressNext();
      expect((await h.showsFile('u2')).positionText, 'File 2 of 3');
      h.commands.pressNext();
      final last = await h.showsFile('u1');
      expect((last.canGoBack, last.canGoOn), (true, false));
      h.commands.pressNext();
      h.commands.pressPrevious();
      final middle = await h.showsFile('u2');
      expect((middle.canGoBack, middle.canGoOn), (true, true));
    },
  );

  test('a file is read again when it is shown, and the newest read of it '
      'counts', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    h.review.holdEachRead = true;
    h.commands.pressNext();
    await h.showsFile('u1');
    h.commands.pressPrevious();
    await h.showsFile('u2');
    h.commands.pressNext();
    await h.showsFile('u1');

    final [first, _, second] = h.review.heldReads;
    second.$2.complete(file('u1', version: 3));
    await h.shows((state) => state.file!.shown.reviewVersion == 3);
    first.$2.complete(file('u1', version: 2));
    await first.$2.future;
    await h.container.pump();
    expect(h.shown.reviewVersion, 3);
  });
}

void _newFileTests() {
  test('files that became ready are told of, and join the review when asked '
      'for, without a sync', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    expect(h.state.hasNewFiles, isFalse);
    h.hear(file('u0'));
    await h.shows((state) => state.hasNewFiles);
    expect(h.state.positionText, 'File 1 of 1');

    h.review.snap = [file('u0'), file('u1')];
    h.commands.pressShowNewFiles();
    final state = await h.shows((state) => !state.hasNewFiles);
    expect((h.fileOnScreen, state.positionText), ('u1', 'File 2 of 2'));
    expect(h.sync.userSyncs, isEmpty);
  });

  test('a batch that its run gets later joins too', () async {
    final h = UploadReviewHarness(
      opened: OpenUploadReview(batchUuid: 'b-1', runId: 'r-1'),
    );
    h.review.snapByBatch.addAll({
      'b-1': [file('u1')],
      'b-2': [file('u0', batch: 'b-2')],
    });
    await h.opens();
    h.overview = uploadsOverview([
      uploadRun('r-0', reviewBatches: ['b-9']),
      uploadRun('r-1', reviewBatches: ['b-1', 'b-2']),
    ]);
    await h.shows((state) => state.hasNewFiles);
    h.commands.pressShowNewFiles();
    final state = await h.shows((state) => !state.hasNewFiles);
    expect(state.positionText, 'File 1 of 2');
    expect(h.watchedBatches.last, ['b-1', 'b-2']);
  });
}

void _importedTests() {
  test('an import moves to the next file and says what was imported, with its '
      'track once the library has it', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    h.commands.pressConfirm(h.shown);
    h.change(file('u2', state: 'committing'));
    await h.shows((state) => state.file!.isImporting);
    expect((h.fileOnScreen, h.state.outcome), ('u2', null));

    h.change(file('u2', state: 'imported', track: 't-2'));
    final next = await h.showsFile('u1');
    expect(next.outcome!.text, '“u2.flac” was imported');
    expect(next.outcome!.trackUuid, isNull);
    h.commands.pressViewTrack('t-2');
    expect(h.destinations, isEmpty);

    final imported = track('t-2');
    h.libraryTracks = [imported];
    await h.shows((state) => state.outcome!.trackUuid == 't-2');
    h.commands.pressViewTrack('t-2');
    expect(h.destinations, [OpenGetInfo(TrackScope(imported))]);

    h.libraryTracks = [];
    final gone = await h.shows((state) => state.outcome!.trackUuid == null);
    expect(gone.outcome!.text, '“u2.flac” was imported');
  });

  test('the last file stays when it turns out to be in the library', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    h.libraryTracks = [track('t-1')];
    await h.opens();
    h.change(file('u1', state: 'duplicate', track: 't-1'));
    final state = await h.shows((state) => state.outcome?.trackUuid == 't-1');
    expect(state.outcome!.text, '“u1.flac” is already in your library');
    expect((state.file!.isDone, state.file!.trackUuid), (true, 't-1'));
  });

  test('a track that another page holds already can be viewed at '
      'once', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    h.libraryTracks = [track('t-1')];
    h.container.listen(libraryTrackProvider('t-1'), (_, _) {});
    await h.container.read(libraryTrackProvider('t-1').future);
    await h.opens();
    h.change(file('u1', state: 'duplicate', track: 't-1'));
    await h.shows((state) => state.outcome != null);
    await h.container.pump();
    expect(h.state.outcome!.trackUuid, 't-1');
  });

  test('only the tracks of the last import and of the file on screen are '
      'watched', () async {
    final h = UploadReviewHarness(
      files: [for (var n = 4; n > 0; n--) file('u$n')],
    );
    h.libraryTracks = [for (var n = 4; n > 0; n--) track('t-$n')];
    await h.opens();
    for (var n = 4; n > 1; n--) {
      h.change(file('u$n', state: 'imported', track: 't-$n'));
      await h.shows((state) => state.outcome?.trackUuid == 't-$n');
      await h.container.pump();
      expect(h.watchedTracks, {'t-$n'});
    }
    h.commands.pressPrevious();
    await h.showsFile('u2');
    h.commands.pressPrevious();
    await h.shows((state) => state.file!.trackUuid == 't-3');
    await h.container.pump();
    expect(h.watchedTracks, {'t-3', 't-2'});
  });

  test('an import of a file that is not on screen moves nothing', () async {
    final h = UploadReviewHarness(files: [file('u3'), file('u2'), file('u1')]);
    await h.opens();
    h.change(file('u2', state: 'imported', track: 't-2'));
    h.change(file('u3', state: 'committing'));
    await h.shows((state) => state.file!.isImporting);
    expect((h.fileOnScreen, h.state.outcome), ('u3', null));
  });

  test('a read of an imported file that failed is made again at the next '
      'change', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    h.libraryTracks = [track('t-2')];
    await h.opens();
    h.review.itemError = noConnection;
    h.change(file('u2', state: 'imported', track: 't-2'));
    expect((await h.showsFile('u1')).outcome!.trackUuid, isNull);

    h.review.itemError = null;
    h.hear(file('u1', state: 'committing'));
    await h.shows((state) => state.outcome!.trackUuid == 't-2');
  });
}

void _statusTests() {
  test('without a file it is empty, until one is ready', () async {
    final h = UploadReviewHarness();
    final state = await h.opens();
    expect(
      state.status,
      const EmptyStatus(message: 'Nothing to review right now.'),
    );
    expect((state.file, state.positionText), (null, null));
    expect((state.canGoBack, state.canGoOn), (false, false));

    h.review.snap = [file('u1')];
    h.commands.pressShowNewFiles();
    expect((await h.showsFile('u1')).status, const ReadyStatus());
  });

  test('a failed load offers Try again only where that can help, and says '
      'what the server said otherwise', () async {
    final failures = {
      noConnection: const ErrorStatus(
        message: 'The files to review need a connection.',
        canRetry: true,
      ),
      apiError(503, 'busy'): const ErrorStatus(
        message: "Couldn't load the files to review.",
        canRetry: true,
      ),
      apiError(503, 'The library is locked.', retryable: false):
          const ErrorStatus(message: 'The library is locked.', canRetry: false),
      apiError(404, 'There is no such upload.'): const ErrorStatus(
        message: 'There is no such upload.',
        canRetry: false,
      ),
    };
    for (final MapEntry(key: failure, value: status) in failures.entries) {
      final h = UploadReviewHarness(files: [file('u1')]);
      h.review.snapshotError = failure;
      expect((await h.opens()).status, status);
      h.review.snapshotError = null;
      h.commands.pressTryAgain();
      expect(
        h.state.status,
        status.canRetry ? const LoadingStatus() : status,
        reason: status.message,
      );
    }
  });

  test('a server that is blocked says why, and the files are read once it is '
      'not', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    h.review.snapshotError = noConnection;
    await h.opens();
    h.blocked = ServerBlockedReason.differentServer;
    await h.shows(
      (state) =>
          state.status ==
          const ErrorStatus(
            message:
                'The files to review are not available: a different server '
                'answers at this address.',
            canRetry: false,
          ),
    );
    h.commands.pressTryAgain();
    h.overview = uploadsOverview(
      const [],
      availability: UploadsAvailability.serverBlocked,
    );
    await h.container.pump();
    h.review.snapshotError = null;
    h.blocked = ServerBlockedReason.none;
    h.overview = uploadsOverview(const []);
    await h.showsFile('u1');
  });

  test('a load that fails after a newer one ended well changes '
      'nothing', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    final held = h.review.snapshotGate = Completer();
    h.open();
    await h.review.snapshotsAsked(1);
    h.review.snapshotGate = null;
    h.cover();
    h.uncover();
    await h.showsFile('u1');
    h.review.snapshotErrorFor['b-1'] = apiError(500, 'broken');
    held.complete();
    await held.future;
    await h.container.pump();
    expect(h.state.status, const ReadyStatus());
    expect(h.state.notice, isNull);
  });
}

void _severalBatchTests() {
  group('a review of several batches', () {
    test('asks for all of them before the first answers, and keeps their '
        'order whichever answers first', () async {
      final h = UploadReviewHarness(
        opened: OpenUploadReview(
          batchUuid: 'b-3',
          moreBatches: const ['b-2', 'b-1'],
        ),
      );
      for (final n in [3, 2, 1]) {
        h.review.snapByBatch['b-$n'] = [file('u$n', batch: 'b-$n')];
        h.review.snapshotGates['b-$n'] = Completer();
      }
      h.open();
      await h.review.snapshotsAsked(1);
      expect(h.review.calls, ['snapshot b-3', 'snapshot b-2', 'snapshot b-1']);

      for (final n in [1, 2, 3]) {
        h.review.snapshotGates['b-$n']!.complete();
      }
      expect((await h.showsFile('u3')).positionText, 'File 1 of 3');
      h.commands.pressNext();
      expect((await h.showsFile('u2')).positionText, 'File 2 of 3');
    });
  });
}

void _reconnectTests() {
  group('a review that could not be read', () {
    test('is read again when the connection is back, and only then', () async {
      final h = UploadReviewHarness(files: [file('u1')]);
      Future<void> connection(UploadsAvailability availability) {
        h.overview = uploadsOverview(const [], availability: availability);
        return h.container.pump();
      }

      int reads(UploadReviewHarness of) =>
          of.review.calls.where((call) => call.startsWith('snapshot')).length;

      await connection(UploadsAvailability.offline);
      h.review.snapshotError = noConnection;
      await h.opens();
      h.review.snapshotError = null;
      await connection(UploadsAvailability.cachedOnly);
      expect(reads(h), 1);

      await connection(UploadsAvailability.available);
      await h.showsFile('u1');
      expect(reads(h), 2);

      await connection(UploadsAvailability.offline);
      await connection(UploadsAvailability.available);
      expect(reads(h), 2);

      // It failed with the connection there, which therefore cannot come back.
      final refused = UploadReviewHarness(files: [file('u1')]);
      refused.review.snapshotError = apiError(503, 'busy');
      await refused.opens();
      refused.sync.set(const TrackSyncState(library: SyncFailedLine()));
      await refused.shows((state) => state.syncLine.isFailure);
      expect(reads(refused), 1);
    });
  });
}
