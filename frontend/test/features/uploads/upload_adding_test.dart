import 'dart:async';
import 'dart:io' show File;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/devices.dart';
import 'uploads_harness.dart';

void main() {
  _fileTests();
  _questionTests();
  _waitingRunTests();
  _readingTests();
  _closedPageTests();
  _keptMessageTests();
  _switchTests();
  _unusableFolderTests();
}

/// A walk that found one file and left something of each kind out.
FolderWalkResult _walk({int archives = 1}) => FolderWalkResult(
  audioFiles: [File('/music/Jazz/a.flac')],
  bytesFound: 3145728,
  otherFiles: 1200,
  unreadableFolders: 1,
  unreadablePaths: ['/music/Jazz/b.flac', '/music/Jazz/c.flac'],
  linksSkipped: 1,
  archivesSkipped: archives,
);

const _emptyWalk = FolderWalkResult(
  audioFiles: [],
  bytesFound: 0,
  otherFiles: 3,
  archivesSkipped: 2,
);

UploadsOverview _waitingFor(List<String> runs, {bool isOffline = false}) =>
    uploadsOverview([
      for (final run in runs) uploadRun(run, state: UploadRunState.needsFolder),
    ], availability: isOffline ? .offline : .available);

/// An open page whose folder panel answers [folders] in turn.
Future<UploadsHarness> _open({
  List<String> folders = const ['/music/Jazz'],
  FolderWalkResult? walk,
}) async {
  final h = await UploadsHarness.create();
  folders.forEach(h.picker.enqueueFolder);
  h.manager.walkResult = walk ?? _walk();
  h.openPage();
  return h;
}

Future<FolderQuestion> _asked(UploadsHarness h) async => (await h.shows(
  uploadAddingStateProvider,
  (state) => state.question != null,
)).question!;

Future<UploadAddingState> _ended(UploadsHarness h) =>
    h.shows(uploadAddingStateProvider, (state) => !state.isAdding);

void _fileTests() {
  test('the picked files are sent once however often Add files is pressed, and '
      'the notice names those left out', () async {
    final h = await _open();
    h.picker.enqueueSelection(
      [pickedFile('b.flac'), pickedFile('a.flac')],
      unavailable: ['locked.flac'],
    );
    h.manager
      ..addGate = Completer()
      ..addResult = const AddFilesResult(
        batchUuids: ['b'],
        leftOut: [LeftOutFile('a.flac', LeftOutReason.empty)],
      );
    h.adding
      ..pressAddFiles()
      ..pressAddFiles()
      ..pressAddFolder();
    await h.called('addFiles');
    expect(h.addingState.isAdding, isTrue);
    expect(h.addingState.canAdd, isFalse);
    h.adding.pressAddFiles();
    h.manager.addGate!.complete();
    final notice = await h.showsNotice('2 files were left out');
    expect(notice!.lines, [
      "locked.flac: The file couldn't be read.",
      'a.flac: The file is empty.',
    ]);
    await _ended(h);
    expect(h.manager.added, [
      ['b.flac', 'a.flac'],
    ]);
    expect((h.picker.picks, h.picker.folderPicks), (1, 0));
  });

  test('more can be added as soon as the upload is stored, and the end of the '
      'first add does not end the second', () async {
    final h = await _open();
    h.picker
      ..enqueueSelection([pickedFile('a.flac')])
      ..enqueueSelection([pickedFile('b.flac')]);
    final first = h.manager.addGate = Completer();
    h.manager.storesRun = true;
    h.adding.pressAddFiles();
    await h.called('addFiles');
    await _ended(h);

    h.manager.storesRun = false;
    final second = h.manager.addGate = Completer();
    h.adding.pressAddFiles();
    await h.calledTimes('addFiles', 2);
    h.manager.addResult = const AddFilesResult(
      batchUuids: [],
      leftOut: [LeftOutFile('a.flac', LeftOutReason.tooLarge)],
    );
    first.complete();
    await h.showsNotice('1 file was left out');
    expect(h.addingState.isAdding, isTrue);
    second.complete();
    await _ended(h);
  });

  test(
    'nothing is picked while uploads are off, and Add folder is offered only '
    'where folders can be picked',
    () async {
      final h = await _open();
      expect(h.addingState.offersAddFolder, isTrue);
      h.overview = uploadsOverview([], availability: .cachedOnly);
      expect(h.addingState.offReason, 'Waiting for the server to answer');
      h.adding
        ..pressAddFiles()
        ..pressAddFolder();
      await h.container.pump();
      expect((h.picker.picks, h.picker.folderPicks), (0, 0));

      final phone = await UploadsHarness.create(device: androidDevice);
      phone.openPage();
      expect(phone.addingState.offersAddFolder, isFalse);
      phone.adding.pressAddFolder();
      await phone.container.pump();
      expect(phone.picker.folderPicks, 0);
    },
  );
}

void _questionTests() {
  test('a folder is asked about, with all that is left out, and sent only on '
      'Upload', () async {
    final h = await _open();
    h.adding.pressAddFolder();
    expect(
      await _asked(h),
      FolderQuestion(
        foundText: '1 audio file (3.0 MB) in\u00a0Jazz',
        leftOutLines: [
          (
            text:
                "1 folder couldn't be read in full, "
                'so not all of its files are included.',
            isProblem: true,
          ),
          (
            text: "2 audio files couldn't be read and are not included.",
            isProblem: true,
          ),
          (text: '1 linked folder or file is not included.', isProblem: false),
          (text: '1 archive is not included.', isProblem: false),
          (text: '1,200 other files ignored', isProblem: false),
        ],
        anotherFolderText: null,
      ),
    );
    expect(h.manager.calls, ['walkFolder']);
    h.adding.pressAddFolder();
    expect(h.picker.folderPicks, 1);

    h.adding
      ..confirmFolder()
      ..confirmFolder();
    expect(h.addingState.question, isNull);
    await _ended(h);
    expect(h.manager.calls, ['walkFolder', 'addFolder']);
    expect(h.manager.folderAdds.single.path, '/music/Jazz');
  });

  test('Cancel sends nothing, and another folder can be added', () async {
    final h = await _open(folders: ['/music/Jazz', '/music/Rock']);
    h.adding.pressAddFolder();
    await _asked(h);
    h.adding.cancelFolder();
    expect(h.addingState.question, isNull);
    await _ended(h);
    h.adding.confirmFolder();
    expect(h.manager.folderAdds, isEmpty);

    h.adding.pressAddFolder();
    expect((await _asked(h)).foundText, '1 audio file (3.0 MB) in\u00a0Rock');
  });

  test('a folder without audio files, or that cannot be read, is told and not '
      'asked about', () async {
    final h = await _open(
      folders: ['/music/Papers', '/music/Locked'],
      walk: _emptyWalk,
    );
    final asked = <FolderQuestion>[];
    h.container.listen(uploadAddingStateProvider, (_, state) {
      if (state.question case final question?) asked.add(question);
    });
    h.adding.pressAddFolder();
    await h.showsNotice(
      'No audio files in Papers. 2 archives are not included.',
    );
    await _ended(h);
    h.manager.walkError = const UploadSourceUnavailable();
    h.adding.pressAddFolder();
    await h.showsNotice("The folder Locked couldn't be read.");
    await _ended(h);
    expect(asked, isEmpty);
    expect(h.manager.folderAdds, isEmpty);
  });
}

void _waitingRunTests() {
  test(
    'the folder an upload waits for continues it without a question',
    () async {
      final h = await _open(folders: ['/music/Jazz', '/music/Jazz']);
      h.overview = _waitingFor(['first', 'second']);
      h.manager.continueAnswer = true;
      h.adding.pressChooseFolder('second');
      await _ended(h);
      h.adding.pressAddFolder();
      await _ended(h);
      expect(h.manager.continued, [
        (runId: 'second', path: '/music/Jazz'),
        (runId: 'first', path: '/music/Jazz'),
      ]);
      expect(h.manager.walked, isEmpty);
      expect(h.manager.folderAdds, isEmpty);
    },
  );

  test('another folder than the one an upload waits for is said in the '
      'question, and sent as a new upload', () async {
    final h = await _open();
    h.overview = _waitingFor(['run']);
    h.adding.pressChooseFolder('run');
    expect(
      (await _asked(h)).anotherFolderText,
      "This isn't the folder this upload was added from. Uploading it starts "
      'a new upload, and the waiting upload stays as it is.',
    );
    expect(h.manager.folderAdds, isEmpty);
    h.adding.confirmFolder();
    await _ended(h);
    expect(h.manager.folderAdds, hasLength(1));
  });

  test('an upload cancelled while its folder was read starts no new one, and '
      'one that waits no longer picks nothing', () async {
    final h = await _open();
    h.overview = _waitingFor(['run']);
    h.manager.onContinue = () async => h.overview = uploadsOverview([]);
    h.adding.pressChooseFolder('run');
    await h.called('continueFolderRun');
    await _ended(h);
    expect(h.manager.walked, isEmpty);

    h.adding.pressChooseFolder('run');
    await h.container.pump();
    expect(h.picker.folderPicks, 1);
  });

  test('offline, the own folder continues an upload and another one is refused '
      'with the reason', () async {
    final h = await _open(
      folders: ['/music/Jazz', '/music/Rock'],
      walk: FolderWalkResult(
        audioFiles: [File('/music/Jazz/a.flac')],
        bytesFound: 1,
        otherFiles: 0,
      ),
    );
    h.overview = _waitingFor(['run'], isOffline: true);
    h.manager.continueAnswer = true;
    h.adding.pressChooseFolder('run');
    await _ended(h);
    expect(h.noticeTitle, isNull);
    h.manager.continueAnswer = false;
    h.adding.pressChooseFolder('run');
    await h.showsNotice(h.addingState.offReason!);
    expect(h.manager.walked, isEmpty);
  });
}

void _readingTests() {
  test('a folder that is read tells how many files were found, and Stop frees '
      'the page for another one at once', () async {
    final h = await _open(folders: ['/music/Jazz', '/music/Rock']);
    final first = h.manager.walkGate = Completer();
    h.adding.pressAddFolder();
    await h.called('walkFolder');
    expect(h.addingState.folderReadText, 'Looking for audio files in Jazz…');
    final foundInJazz = h.manager.walkProgress!;
    foundInJazz(1200);
    expect(
      h.addingState.folderReadText,
      'Looking for audio files in Jazz: 1,200 found',
    );
    final isStopped = h.manager.walkStopped!;
    expect(isStopped(), isFalse);

    h.adding.pressStopReading();
    expect(isStopped(), isTrue);
    expect(h.addingState.folderReadText, isNull);
    expect(h.addingState.canAdd, isTrue);

    final second = h.manager.walkGate = Completer();
    h.adding.pressAddFolder();
    await h.calledTimes('walkFolder', 2);
    foundInJazz(5000);
    first.complete();
    await h.container.pump();
    expect(h.addingState.folderReadText, 'Looking for audio files in Rock…');
    expect(h.addingState.question, isNull);
    second.complete();
    expect((await _asked(h)).foundText, endsWith('in\u00a0Rock'));
  });

  test('the folder of a waiting upload that is stopped while it is read is not '
      'read as a new one', () async {
    final h = await _open(folders: ['/music/Jazz', '/music/Jazz']);
    h.overview = _waitingFor(['run']);
    for (final press in [
      h.adding.pressAddFolder,
      () => h.adding.pressChooseFolder('run'),
    ]) {
      final read = Completer<void>();
      h.manager
        ..calls.clear()
        ..onContinue = () => read.future;
      press();
      await h.called('continueFolderRun');
      h.adding.pressStopReading();
      expect(h.manager.continueStopped!(), isTrue);
      expect(h.addingState.canAdd, isTrue);
      read.complete();
      await h.container.pump();
      expect(h.manager.calls, ['continueFolderRun']);
      expect(h.noticeTitle, isNull);
    }
  });

  test('a folder that cannot be read after Stop is not told', () async {
    final h = await _open(folders: ['/music/Jazz', '/music/Rock']);
    for (final error in const [
      FormatException('gone'),
      UploadSourceUnavailable(),
    ]) {
      final walk = h.manager.walkGate = Completer();
      h.manager
        ..calls.clear()
        ..walkError = error;
      h.adding.pressAddFolder();
      await h.called('walkFolder');
      h.adding.pressStopReading();
      walk.complete();
      await h.container.pump();
      expect(h.addingState.canAdd, isTrue);
      expect(h.noticeTitle, isNull);
    }
  });
}

void _closedPageTests() {
  test('what is picked or read after the page was closed sends nothing and '
      'says nothing on the next one', () async {
    final h = await _open(folders: ['/music/Jazz', '/music/Rock']);
    final panel = h.picker.gate = Completer();
    h.picker.enqueueSelection([pickedFile('a.flac')], unavailable: ['b.flac']);
    h.adding.pressAddFiles();
    await h.panelOpened();
    await h.closePage();
    panel.complete();
    h.picker.gate = null;

    h.openPage();
    final walk = h.manager.walkGate = Completer();
    h.adding.pressAddFolder();
    await h.called('walkFolder');
    final isStopped = h.manager.walkStopped!;
    await h.closePage();
    expect(isStopped(), isTrue);
    h.manager.walkError = const FormatException('gone');
    walk.complete();

    h.openPage();
    h.manager
      ..walkGate = null
      ..walkError = null;
    h.adding.pressAddFolder();
    await _asked(h);
    await h.closePage();
    h.openPage();
    expect(h.addingState.question, isNull);
    h.adding.confirmFolder();
    await h.container.pump();
    expect(h.manager.calls, ['walkFolder', 'walkFolder']);
    expect(h.noticeTitle, isNull);
  });

  test('the own folder of a waiting upload is read on after the page was '
      'closed', () async {
    final h = await _open();
    h.overview = _waitingFor(['run']);
    final read = Completer<void>();
    h.manager.onContinue = () => read.future;
    h.adding.pressChooseFolder('run');
    await h.called('continueFolderRun');
    await h.closePage();
    expect(h.manager.continueStopped!(), isFalse);
    read.complete();
    h.openPage();
    await h.container.pump();
    expect(h.manager.calls, ['continueFolderRun']);
    expect(h.picker.folderPicks, 1);
  });
}

void _keptMessageTests() {
  group('the message of the page', () {
    test('what was left out of files read after the page was closed is told '
        'on the next one until it is dismissed, and what failed then is '
        'not', () async {
      final h = await _open(folders: ['/music/Jazz', '/music/Rock']);
      h.picker.enqueueSelection([pickedFile('a.flac'), pickedFile('b.flac')]);
      final read = h.manager.addGate = Completer();
      h.manager.addResult = const AddFilesResult(
        batchUuids: ['batch'],
        leftOut: [LeftOutFile('b.flac', LeftOutReason.tooLarge)],
      );
      h.adding.pressAddFiles();
      await h.called('addFiles');
      await h.closePage();
      read.complete();
      await h.container.pump();
      h.openPage();
      final told = h.container.read(uploadsNoticeProvider);
      expect(told?.title, '1 file was left out');
      expect(told!.lines, [
        'b.flac: The file is larger than the server accepts.',
      ]);

      for (final error in const [
        UploadSourceUnavailable(),
        FormatException('gone'),
      ]) {
        final walk = h.manager.walkGate = Completer();
        h.manager
          ..calls.clear()
          ..walkError = error;
        h.adding.pressAddFolder();
        await h.called('walkFolder');
        await h.closePage();
        walk.complete();
        await h.container.pump();
        h.openPage();
        expect(h.container.read(uploadsNoticeProvider), told);
      }

      h.container.read(uploadsNoticeCommandsProvider).dismissNotice();
      await h.closePage();
      h.openPage();
      expect(h.noticeTitle, isNull);
    });
  });
}

void _switchTests() {
  test('Import without review is that of the settings, and a folder is sent '
      'with what the switch says at Upload', () async {
    final h = await _open();
    expect(h.addingState.importWithoutReview, isFalse);
    h.adding.pressAddFolder();
    await _asked(h);
    h.adding
      ..setImportWithoutReview(isOn: true)
      ..confirmFolder();
    expect(h.addingState.importWithoutReview, isTrue);
    await _ended(h);
    expect(h.manager.folderAdds.single.autoImport, isTrue);
    await h.shows(
      settingsProvider,
      (settings) => settings.get(Setting.importWithoutReview),
    );

    await h.container
        .read(settingsProvider.notifier)
        .set(Setting.importWithoutReview, false);
    expect(h.addingState.importWithoutReview, isFalse);
  });
  test('a switch that could not be stored goes back, and the page says '
      'so', () async {
    final h = await UploadsHarness.create();
    final container = h.newContainer(
      overrides: [settingsProvider.overrideWith(_FullSettings.new)],
    );
    final adding = container.listen(uploadAddingStateProvider, (_, _) {});
    container
        .read(uploadAddingCommandsProvider)
        .setImportWithoutReview(isOn: true);
    expect(adding.read().importWithoutReview, isTrue);
    await container.pump();
    expect(adding.read().importWithoutReview, isFalse);
    expect(
      container.read(uploadsNoticeProvider)!.title,
      'Something went wrong. Try again.',
    );
  });
}

/// The settings of a device that stores nothing.
class _FullSettings extends SettingsNotifier {
  @override
  Future<void> set<T extends Object>(Setting<T> setting, T value) async =>
      throw StateError('not saved');
}

void _unusableFolderTests() {
  test('a waiting upload is told of a folder without audio files, however the '
      'folder was chosen', () async {
    final h = await _open(
      folders: ['/music/Jazz', '/music/Jazz'],
      walk: _emptyWalk,
    );
    h.manager.continueAnswer = true;
    h.overview = _waitingFor(['run']);
    final presses = [
      () => h.adding.pressChooseFolder('run'),
      () => h.adding.pressAddFolder(),
    ];

    for (final press in presses) {
      press();
      final notice = await h.showsNotice(
        'No audio files in Jazz. 2 archives are not included.',
      );
      expect(notice!.lines, isEmpty);
      await _ended(h);
      h.container.read(uploadsNoticeCommandsProvider).dismissNotice();
    }
    expect(h.manager.walked, isEmpty);
    expect(h.manager.folderAdds, isEmpty);
  });

  test('a folder of unreadable audio is not said to hold none', () async {
    final h = await _open(
      walk: const FolderWalkResult(
        audioFiles: [],
        bytesFound: 0,
        otherFiles: 0,
        unreadablePaths: ['/music/Jazz/b.flac'],
      ),
    );
    h.manager.continueAnswer = true;
    h.overview = _waitingFor(['run']);

    h.adding.pressChooseFolder('run');

    await h.showsNotice("The folder Jazz couldn't be read.");
  });

  test('a continued upload names the files that cannot be read and counts the '
      'folder', () async {
    final h = await _open(
      folders: ['/music/Jazz', '/music/Jazz'],
      walk: FolderWalkResult(
        audioFiles: [File('/music/Jazz/a.flac')],
        bytesFound: 1,
        otherFiles: 0,
        unreadableFolders: 1,
        unreadablePaths: ['/music/Jazz/c.flac', '/music/Jazz/b.flac'],
      ),
    );
    h.manager.continueAnswer = true;
    h.overview = _waitingFor(['run']);

    h.adding.pressChooseFolder('run');

    final notice = await h.showsNotice('2 files were left out');
    expect(notice!.lines, [
      "c.flac: The file couldn't be read.",
      "b.flac: The file couldn't be read.",
      "1 folder couldn't be read in full, so not all of its files are "
          'included.',
    ]);
    await _ended(h);

    h.manager.walkResult = FolderWalkResult(
      audioFiles: [File('/music/Jazz/a.flac')],
      bytesFound: 1,
      otherFiles: 0,
      unreadableFolders: 1,
    );
    h.adding.pressChooseFolder('run');

    final folderOnly = await h.showsNotice(
      "1 folder couldn't be read in full, so not all of its files are "
      'included.',
    );
    expect(folderOnly!.lines, isEmpty);
  });
}
