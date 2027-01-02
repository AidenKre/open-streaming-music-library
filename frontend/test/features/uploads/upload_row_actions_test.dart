import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/file_location.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/devices.dart';
import '../../helpers/upload_state_chips.dart';
import 'uploads_harness.dart';

void main() {
  _offerTests();
  _goneTests();
  _openingTests();
  _sendingTests();
  _uploadAnywayTests();
  _uploadAnywayReasonTests();
  _showFileTests();
}

/// What the row of each state offers for a file picked on this computer.
const _offered = {
  'allocating': [UploadRowAction.cancel],
  'allocated': [UploadRowAction.cancel],
  'transferring': [UploadRowAction.cancel],
  'receiving': [UploadRowAction.cancel],
  'validating': [UploadRowAction.cancel],
  'review_ready': [UploadRowAction.reviewTags, UploadRowAction.cancel],
  'duplicate_conflict': [UploadRowAction.reviewTags, UploadRowAction.cancel],
  'review_submitted': <UploadRowAction>[],
  'committing': <UploadRowAction>[],
  'on_other_device': [UploadRowAction.cancel],
  'needs_reselect': [
    UploadRowAction.reselectFile,
    UploadRowAction.showFile,
    UploadRowAction.cancel,
  ],
  'source_changed': [
    UploadRowAction.reselectFile,
    UploadRowAction.showFile,
    UploadRowAction.cancel,
  ],
  'failed': [
    UploadRowAction.retry,
    UploadRowAction.showFile,
    UploadRowAction.cancel,
  ],
  'rejected': [UploadRowAction.showFile, UploadRowAction.cancel],
  'imported': [UploadRowAction.dismiss],
  'duplicate': [UploadRowAction.uploadAnyway, UploadRowAction.dismiss],
  'expanded': [UploadRowAction.showFiles],
  'cancelling': <UploadRowAction>[],
  'cancelled': [UploadRowAction.dismiss],
  'expired': [UploadRowAction.showFile, UploadRowAction.dismiss],
};

/// What stays on without the server.
const _onWithoutServer = {
  UploadRowAction.cancel,
  UploadRowAction.dismiss,
  UploadRowAction.showFile,
  UploadRowAction.uploadAnyway,
};

Future<Map<String, List<UploadRowButton>>> _buttons(UploadsHarness h) async => {
  for (final (i, state) in chipOfState.keys.indexed)
    state: (await h.row(i)).buttons,
};

void _offerTests() {
  test('each row offers exactly what its state allows, and without the server '
      'only what needs none is on', () async {
    final h = await UploadsHarness.create();
    for (final (i, state) in chipOfState.keys.indexed) {
      await h.store(state, state, index: i, retryable: state == 'failed');
    }
    h.openPage();
    expect(await _buttons(h), {
      for (final state in chipOfState.keys)
        state: [
          for (final action in _offered[state]!)
            UploadRowButton(action, isOn: true),
        ],
    });

    h.overview = uploadsOverview([], transfersPaused: true);
    expect(await _buttons(h), {
      for (final state in chipOfState.keys)
        state: [
          for (final action in _offered[state]!)
            UploadRowButton(action, isOn: _onWithoutServer.contains(action)),
        ],
    });
  });

  test('a row whose file is not on this device, or on a device without a file '
      'manager, does not offer what needs it', () async {
    final h = await UploadsHarness.create(device: iPhoneDevice);
    await h.store('here', 'rejected');
    await h.store('there', 'duplicate', index: 1, isPickedHere: false);
    h.openPage();
    List<UploadRowAction> actions(UploadRowReady row) => [
      for (final button in row.buttons) button.action,
    ];
    expect(actions(await h.row(0)), [UploadRowAction.cancel]);
    expect(actions(await h.row(1)), [UploadRowAction.dismiss]);
  });
}

void _goneTests() {
  test('a press on an action whose row is gone, or no longer offers it, sends '
      'nothing, opens nothing and says nothing', () async {
    final h = await UploadsHarness.create();
    for (final (i, (id, state)) in const [
      ('gone', 'review_ready'),
      ('imported', 'failed'),
      ('checked', 'needs_reselect'),
      ('review', 'review_ready'),
      ('last', 'transferring'),
    ].indexed) {
      await h.store(id, state, index: i, retryable: state == 'failed');
    }
    h.openPage();
    for (var i = 0; i < 5; i++) {
      await h.row(i);
    }
    await h.remove('gone');
    await h.changeState('imported', 'imported');
    await h.changeState('checked', 'validating');
    await h.changeState('review', 'committing');

    h.commands
      ..pressRowAction('gone', UploadRowAction.reviewTags)
      ..pressRowAction('gone', UploadRowAction.cancel)
      ..pressRowAction('imported', UploadRowAction.retry)
      ..pressRowAction('imported', UploadRowAction.cancel)
      ..pressRowAction('checked', UploadRowAction.reselectFile)
      ..pressRowAction('review', UploadRowAction.reviewTags)
      ..pressRowAction('last', UploadRowAction.cancel);
    await h.called('cancel last');
    expect(h.manager.calls, ['cancel last']);
    expect(h.picker.picks, 0);
    expect(h.destinations, isEmpty);
    expect(h.noticeTitle, isNull);
  });

  test('a cancel whose upload goes while it is sent leaves no error', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'transferring');
    await h.store('b', 'failed', index: 1, retryable: true);
    h.manager.cancelError = const UploadIntentMissing();
    h.manager.retryOutcomes['b'] = RetryOutcome.notRetryable;
    h.openPage();
    h.commands
      ..pressRowAction('a', UploadRowAction.cancel)
      ..pressRowAction('b', UploadRowAction.retry);
    await h.showsNotice("This file can't be retried.");
    expect(h.manager.calls, ['cancel a', 'retry b']);
  });
}

void _openingTests() {
  test('Review tags opens the review of the upload at that file, Show files '
      'those of the archive', () async {
    final h = await UploadsHarness.create();
    await h.store('song', 'review_ready');
    await h.store('zip', 'expanded', index: 1);
    h.openPage();
    h.commands
      ..pressRowAction('song', UploadRowAction.reviewTags)
      ..pressRowAction('zip', UploadRowAction.showFiles);
    await h.opened(2);
    expect(h.destinations, [
      OpenUploadReview(batchUuid: 'batch-of-song', startAt: 'song'),
      const OpenUploadChildren(batchUuid: 'batch-of-zip', itemUuid: 'zip'),
    ]);
  });
}

void _sendingTests() {
  test('a second press on an action under way does nothing, and one after it '
      'ended acts again', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'failed', retryable: true);
    await h.store('b', 'transferring', index: 1);
    h.openPage();
    final retry = h.manager.retryGate = Completer();
    final cancel = h.manager.cancelGate = Completer();
    h.commands
      ..pressRowAction('a', UploadRowAction.retry)
      ..pressRowAction('b', UploadRowAction.cancel);
    await h.called('retry a');
    await h.called('cancel b');
    h.commands
      ..pressRowAction('a', UploadRowAction.retry)
      ..pressRowAction('b', UploadRowAction.cancel)
      ..pressRowAction('a', UploadRowAction.cancel);
    await h.called('cancel a');
    expect(h.manager.calls, ['retry a', 'cancel b', 'cancel a']);

    h.manager.retryOutcomes['a'] = RetryOutcome.changed;
    retry.complete();
    cancel.complete();
    await h.showsNotice(
      'This file changed on the server. Check its status and try again.',
    );
    h.commands.pressRowAction('a', UploadRowAction.retry);
    await h.calledTimes('retry a', 2);
  });

  test('Dismiss takes the row off the list, and a failed cancel is told until '
      'its notice is dismissed', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'imported');
    await h.store('b', 'allocated', index: 1);
    h.manager.cancelError = StateError('disk I/O error at /music/b.flac');
    h.openPage();
    h.commands
      ..pressRowAction('a', UploadRowAction.dismiss)
      ..pressRowAction('b', UploadRowAction.cancel);
    await h.showsNotice('Something went wrong. Try again.');
    expect(h.manager.calls, ['dismiss a', 'cancel b']);
    h.container.read(uploadsNoticeCommandsProvider).dismissNotice();
    expect(h.noticeTitle, isNull);
  });

  test('Reselect file offers the picked file; another one is told, and a panel '
      'that was closed says nothing', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'source_changed');
    h.manager.reselectOutcome = ReselectOutcome.differentFile;
    h.openPage();
    h.picker
      ..enqueueSelection([])
      ..enqueueSelection([pickedFile('other.flac')])
      ..enqueueSelection([], unavailable: ['locked.flac']);
    h.commands.pressRowAction('a', UploadRowAction.reselectFile);
    await h.panelOpened();
    await h.container.pump();
    expect(h.noticeTitle, isNull);
    expect(h.manager.calls, isEmpty);

    h.commands.pressRowAction('a', UploadRowAction.reselectFile);
    await h.showsNotice(
      "That's a different file. Pick the same file that was added.",
    );
    expect(h.manager.calls, ['reselect a other.flac']);

    h.commands.pressRowAction('a', UploadRowAction.reselectFile);
    await h.showsNotice("That file couldn't be read.");
    expect(h.manager.calls, hasLength(1));
  });

  test('one file panel is open at a time, and another row can open it after it '
      'closed', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'needs_reselect');
    await h.store('b', 'needs_reselect', index: 1);
    await h.store('c', 'allocated', index: 2);
    h.openPage();
    final gate = h.picker.gate = Completer();
    h.commands.pressRowAction('a', UploadRowAction.reselectFile);
    await h.panelOpened();
    h.commands
      ..pressRowAction('b', UploadRowAction.reselectFile)
      ..pressRowAction('c', UploadRowAction.cancel);
    await h.called('cancel c');
    expect(h.picker.picks, 1);

    gate.complete();
    await h.container.pump();
    h.picker.enqueueSelection([pickedFile('b.flac')]);
    h.commands.pressRowAction('b', UploadRowAction.reselectFile);
    await h.called('reselect b b.flac');
  });

  test('a file picked after the page was closed is not sent', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'needs_reselect');
    h.openPage();
    final gate = h.picker.gate = Completer();
    h.picker.enqueueSelection([pickedFile('a.flac')]);
    h.commands.pressRowAction('a', UploadRowAction.reselectFile);
    await h.panelOpened();
    await h.closePage();
    gate.complete();
    h.openPage();
    await h.store('b', 'allocated', index: 1);
    h.commands.pressRowAction('b', UploadRowAction.cancel);
    await h.called('cancel b');
    expect(h.manager.calls, ['cancel b']);
  });
}

void _uploadAnywayTests() {
  test('Upload anyway asks for the file only when it cannot be read or has '
      'changed, and sends the one that was picked', () async {
    final h = await UploadsHarness.create();
    await h.store('here', 'duplicate');
    await h.store('gone', 'duplicate', index: 1);
    await h.store('changed', 'duplicate', index: 2);
    h.openPage();
    h.commands.pressRowAction('here', UploadRowAction.uploadAnyway);
    await h.called('uploadAnyway here');
    await h.container.pump();
    expect(h.picker.picks, 0);

    h.manager.uploadAnywayOutcomes.addAll([
      ReselectOutcome.unreadable,
      ReselectOutcome.accepted,
      ReselectOutcome.differentFile,
      ReselectOutcome.differentFile,
    ]);
    h.picker
      ..enqueueSelection([pickedFile('found.flac')])
      ..enqueueSelection([pickedFile('wrong.flac')]);
    h.commands.pressRowAction('gone', UploadRowAction.uploadAnyway);
    await h.called('uploadAnyway gone found.flac');
    expect(h.noticeTitle, isNull);

    h.commands.pressRowAction('changed', UploadRowAction.uploadAnyway);
    await h.showsNotice(
      "That's a different file. Pick the same file that was added.",
    );
    expect(h.manager.calls, [
      'uploadAnyway here',
      'uploadAnyway gone',
      'uploadAnyway gone found.flac',
      'uploadAnyway changed',
      'uploadAnyway changed wrong.flac',
    ]);
  });
}

void _uploadAnywayReasonTests() {
  const why =
      "The file you added can't be found, or it has changed. Pick it again to "
      'upload it.';

  test('Upload anyway says why it opens a panel, that nothing was uploaded '
      'when it is closed, and nothing once the file is sent', () async {
    final h = await UploadsHarness.create();
    await h.store('gone', 'duplicate');
    h.openPage();
    final gate = h.picker.gate = Completer<void>();
    h.manager.uploadAnywayOutcomes.add(ReselectOutcome.unreadable);
    h.commands.pressRowAction('gone', UploadRowAction.uploadAnyway);
    await h.panelOpened();
    expect(h.noticeTitle, why);

    gate.complete();
    await h.showsNotice('Nothing was uploaded.');
    expect(h.manager.calls, ['uploadAnyway gone']);

    h.picker.gate = null;
    h.picker.enqueueSelection([pickedFile('found.flac')]);
    h.manager.uploadAnywayOutcomes.addAll([
      ReselectOutcome.differentFile,
      ReselectOutcome.accepted,
    ]);
    h.commands.pressRowAction('gone', UploadRowAction.uploadAnyway);
    await h.called('uploadAnyway gone found.flac');
    await h.container.pump();
    expect(h.noticeTitle, isNull);
  });
}

void _showFileTests() {
  test(
    'Show file opens the folder of the file, and says so when it cannot',
    () async {
      final h = await UploadsHarness.create();
      await h.store('a', 'rejected');
      h.openPage();
      h.commands.pressRowAction('a', UploadRowAction.showFile);
      await h.fileShown(1);
      expect(h.files.shown, ['/music/a.flac']);
      expect(h.noticeTitle, isNull);

      h.files.answer = ShowFileAnswer.notOpened;
      h.commands.pressRowAction('a', UploadRowAction.showFile);
      final notice = await h.showsNotice(
        "The file's folder couldn't be opened.",
      );
      expect('$notice ${notice!.lines}', isNot(contains('/music')));
    },
  );

  test('a file that waits for the folder of its upload offers neither the file '
      'panel nor its place', () async {
    final h = await UploadsHarness.create();
    await h.store('a', 'needs_reselect', runId: 'run');
    h.openPage();
    h.overview = uploadsOverview([
      uploadRun('run', state: UploadRunState.needsFolder),
    ]);
    final row = await h.row(0);
    expect(row.statusText, 'Waiting for the folder');
    expect(row.buttons, const [
      UploadRowButton(UploadRowAction.cancel, isOn: true),
    ]);
  });
}
