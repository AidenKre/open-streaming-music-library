import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';
import 'uploads_harness.dart';

void main() {
  _twoUploadsTests();
  _progressTests();
  _ignoredTests();
}

const _limitText =
    'This upload would take your library past its storage limit. Delete '
    "tracks or ask the server's admin to raise the limit, then add the files "
    'again.';

Future<UploadsHarness> _open(List<UploadRunSummary> runs) async {
  final h = await UploadsHarness.create();
  h
    ..openPage()
    ..overview = uploadsOverview(runs);
  return h;
}

/// The progress of the only upload.
Future<UploadRunProgress?> _progressOf(UploadRunSummary run) async =>
    (await _open([run])).runsState.runs.single.progress;

void _twoUploadsTests() {
  test('two uploads at once each say how far they are, and Cancel, Choose '
      'folder and Try again act on the one they were pressed on', () async {
    final h = await _open([
      uploadRun(
        'z-first',
        state: UploadRunState.needsFolder,
        filesFound: 3000,
        imported: 1200,
        queued: 1,
        importFailed: 5,
      ),
      uploadRun(
        'a-second',
        state: UploadRunState.needsFolder,
        filesFound: 7,
        imported: 4,
        queued: 2,
        importFailed: 2,
      ),
    ]);
    expect(
      [
        for (final run in h.runsState.runs)
          (run.id, run.progress!.text, run.progress!.fraction),
      ],
      [
        ('z-first', '1,200 of 3,000 done', 0.4),
        ('a-second', '4 of 7 done', 4 / 7),
      ],
    );

    h.runs.pressRetryRunImports('a-second');
    h.picker.enqueueFolder('/music/Jazz');
    h.manager.continueAnswer = true;
    h.adding.pressChooseFolder('a-second');
    await h.shows(uploadAddingStateProvider, (state) => !state.isAdding);
    h.runs
      ..pressCancelRun('a-second')
      ..confirmCancelRun();
    expect(h.manager.continued, [(runId: 'a-second', path: '/music/Jazz')]);
    expect(
      h.manager.calls,
      containsAllInOrder(['retryFailedImports a-second', 'cancelRun a-second']),
    );
    expect(h.manager.calls.where((call) => call.contains('z-first')), isEmpty);
  });

  test('only the upload with files over the storage limit says what can be '
      'done about them', () async {
    final h = await _open([
      uploadRun('fits', filesFound: 2, queued: 2),
      uploadRun('over', filesFound: 9, imported: 2, notSentLimit: 7),
      uploadRun(
        'still counts',
        state: UploadRunState.preparing,
        filesFound: 9,
        notSentLimit: 1,
      ),
    ]);
    expect(
      [for (final run in h.runsState.runs) run.limitText],
      [null, _limitText, null],
    );
  });
}

void _progressTests() {
  test('a file is done once it needs nothing more: sent, in the library '
      'already or left out, but not while the server receives it', () async {
    final progress = await _progressOf(
      uploadRun(
        'run',
        filesFound: 20,
        filesPrepared: 20,
        imported: 1,
        alreadyOnServer: 2,
        leftOut: 3,
        receiving: 5,
        queued: 9,
      ),
    );
    expect(progress, const UploadRunProgress(done: 6, total: 20));
  });

  test('a file that was only looked at is not done', () async {
    final progress = await _progressOf(
      uploadRun(
        'run',
        state: UploadRunState.preparing,
        filesFound: 9,
        filesPrepared: 8,
        imported: 1,
      ),
    );
    expect(progress, const UploadRunProgress(done: 1, total: 9));
  });

  test('files whose rows were deleted long after they ended stay done, and '
      'those over the storage limit do not become done', () async {
    final h = await _open([
      uploadRun('all sent', filesFound: 50, filesPrepared: 50, imported: 1),
      uploadRun('one left', filesFound: 50, filesPrepared: 50, queued: 1),
      uploadRun(
        'over the limit',
        filesFound: 50,
        filesPrepared: 50,
        notSentLimit: 20,
      ),
      uploadRun(
        'stopped',
        state: UploadRunState.stoppedAtLimit,
        filesFound: 50,
        filesPrepared: 40,
        notSentLimit: 30,
        queued: 5,
      ),
    ]);
    expect(
      [for (final run in h.runsState.runs) run.progress!.text],
      ['50 of 50 done', '49 of 50 done', '30 of 50 done', '15 of 50 done'],
    );
  });

  test('never more is done than was found', () async {
    final progress = await _progressOf(
      uploadRun('run', filesFound: 3, imported: 4),
    );
    expect(progress!.text, '3 of 3 done');
    expect(progress.fraction, 1);
  });

  test('without the number of files found, and once cancelled, an upload says '
      'nothing of its progress, while one beside it does', () async {
    final h = await _open([
      uploadRun('unknown', imported: 2),
      uploadRun(
        'cancelled',
        state: UploadRunState.cancelled,
        filesFound: 5,
        imported: 2,
      ),
      uploadRun('known', filesFound: 5, queued: 5),
    ]);
    expect(
      [for (final run in h.runsState.runs) run.progress?.text],
      [null, null, '0 of 5 done'],
    );
  });
}

void _ignoredTests() {
  test('the panel of a folder says how many other files it held, also after '
      'the page was closed, and is silent where that is unknown or '
      'none', () async {
    final h = await _open([]);
    for (final (run, otherFiles) in [('some', 1200), ('none', 0)]) {
      h.picker.enqueueFolder('/music/$run');
      h.manager
        ..storesRun = true
        ..storedRunId = run
        ..walkResult = FolderWalkResult(
          audioFiles: [File('/music/$run/a.flac')],
          bytesFound: 5,
          otherFiles: otherFiles,
        );
      h.adding.pressAddFolder();
      await h.shows(uploadAddingStateProvider, (s) => s.question != null);
      h.adding.confirmFolder();
      await h.shows(uploadAddingStateProvider, (s) => !s.isAdding);
    }
    await h.closePage();
    h
      ..openPage()
      ..overview = uploadsOverview([
        uploadRun('earlier'),
        uploadRun('none'),
        uploadRun('some'),
      ]);
    expect(
      [for (final run in h.runsState.runs) run.ignoredText],
      [null, null, '1,200 other files ignored'],
    );
  });

  test('a folder that is chosen again gives its upload the count of that '
      'read, and one that is not its folder does not', () async {
    final h = await _open([
      uploadRun('waits', state: UploadRunState.needsFolder),
      uploadRun('other', state: UploadRunState.needsFolder),
    ]);
    List<String?> ignored() => [
      for (final run in h.runsState.runs) run.ignoredText,
    ];
    // Another folder without audio files is not offered as a new upload, which
    // would wait for an answer.
    for (final (isItsFolder, audioFiles, expected) in [
      (false, <File>[], null),
      (true, [File('/music/Jazz/a.flac')], '3 other files ignored'),
    ]) {
      h.manager.walkResult = FolderWalkResult(
        audioFiles: audioFiles,
        bytesFound: 0,
        otherFiles: 3,
      );
      h.picker.enqueueFolder('/music/Jazz');
      h.manager.continueAnswer = isItsFolder;
      h.adding.pressChooseFolder('waits');
      await h.shows(uploadAddingStateProvider, (s) => !s.isAdding);
      expect(ignored(), [expected, null]);
    }
  });
}
