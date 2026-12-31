// Uploads that wait, stop or are continued: each keeps a way on and a way to
// end it.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/dismissed_uploads.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/devices.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';

Future<UploadHarness> _harness() async {
  final h = await UploadHarness.create();
  addTearDown(h.dispose);
  await h.manager.quiesce();
  h.manager = h.build();
  return h;
}

/// The folder 'Music', which holds nothing on disk.
Directory _music(UploadHarness h) =>
    Directory('${h.dir.path}/Music')..createSync();

/// A folder upload of [found] files of [root], in [state].
Future<String> _run(
  UploadHarness h,
  Directory root, {
  required String state,
  int found = 3,
  int? prepared,
}) async {
  final run = await h.runs.create(
    h.token,
    kind: UploadRunKind.folder,
    label: 'Music',
    rootPath: root.path,
    autoImport: false,
    filesFound: found,
  );
  await h.runs.update(
    h.token,
    run.runId,
    state: state,
    filesPrepared: Value(prepared),
  );
  return run.runId;
}

/// One file of the upload [runId] per state of [states].
Future<void> _files(
  UploadHarness h,
  String runId,
  List<String> states, {
  String folder = '/nowhere',
  List<String>? names,
}) async {
  for (final (i, state) in states.indexed) {
    final name = '${names?[i] ?? 'f$i'}.flac';
    await h.store.insertAll(h.token, [
      NewUploadIntent(
        itemUuid: '$runId-$i',
        batchUuid: 'batch-of-$runId',
        selectionIndex: i,
        displayName: name,
        runId: runId,
        descriptor: UploadSourceDescriptor(
          path: '$folder/$name',
          length: 3,
          sha256: 'ab' * 32,
          mtimeMs: null,
        ),
      ),
    ], state: .of(state));
  }
}

Future<UploadRun> _stored(UploadHarness h, String runId) async =>
    (await h.runs.find(h.token, runId))!;

/// The upload [runId] once it is not being prepared.
Future<UploadRun> _prepared(UploadHarness h, String runId) async => (await h
    .runs
    .watchForBinding(h.token)
    .map((runs) => runs.singleWhere((run) => run.runId == runId))
    .firstWhere((run) => run.state != UploadRunState.preparing));

/// Lists [root] as 'a.flac', 'b.flac', 'c.flac' and a folder that cannot be
/// listed. Of the three files, only those on disk can be read.
final class _Locked extends IOOverrides {
  _Locked(this.root);
  final String root;

  @override
  Directory createDirectory(String path) => path == root
      ? _Folder(path, [
          for (final name in ['a', 'b', 'c']) File('$path/$name.flac'),
          _Folder('$path/locked', null),
        ])
      : super.createDirectory(path);
}

class _Folder implements Directory {
  _Folder(this.path, this._entries);
  @override
  final String path;

  /// Null: the folder cannot be listed.
  final List<FileSystemEntity>? _entries;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => switch (_entries) {
    final entries? => Stream.fromIterable(entries),
    null => Stream.error(const FileSystemException('locked')),
  };

  @override
  String resolveSymbolicLinksSync() => path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _restartTests() {
  group('after a restart', () {
    test('an upload whose folder holds nothing now waits for its folder and '
        'keeps its number of files', () async {
      final h = await _harness();
      final runId = await _run(h, _music(h), state: UploadRunState.preparing);

      h.manager.start();
      final run = await _prepared(h, runId);

      expect((run.state, run.filesFound), ('needs_folder', 3));
    });

    test('an upload with a folder that cannot be listed now waits for its '
        'folder and keeps its number of files', () async {
      final h = await _harness();
      final root = _music(h);
      File('${root.path}/a.flac').writeAsStringSync('a');
      final runId = await _run(h, root, state: UploadRunState.preparing);

      final run = await IOOverrides.runWithIOOverrides(() {
        h.manager.start();
        return _prepared(h, runId);
      }, _Locked(root.path));

      expect((run.state, run.filesFound), ('needs_folder', 3));
    });

    test('a Mac asks for the folder of an upload that stopped at the limit and '
        'has files to send, and counts the deleted files as left', () async {
      final h = await _harness();
      h.capabilities = macDevice;
      h.manager = h.build();
      final root = _music(h);
      final sends = await _run(
        h,
        root,
        state: UploadRunState.stoppedAtLimit,
        found: 9,
        prepared: 7,
      );
      await _files(h, sends, ['allocated', 'allocating', 'imported']);
      final sent = await _run(
        h,
        root,
        state: UploadRunState.stoppedAtLimit,
        prepared: 3,
      );
      await _files(h, sent, ['validating', 'imported']);

      h.manager.start();
      await h.pump();

      final asked = await _stored(h, sends);
      expect((asked.state, asked.filesPrepared), ('needs_folder', 3));
      final kept = await _stored(h, sent);
      expect((kept.state, kept.filesPrepared), ('stopped_at_limit', 3));
    });
  });
}

void _continueTests() {
  group('continued with its folder', () {
    test('a folder without audio files changes nothing', () async {
      final h = await _harness();
      final root = _music(h);
      final runId = await _run(h, root, state: UploadRunState.needsFolder);

      final walk = await h.manager.continueFolderRun(runId, root.path);

      expect(walk!.audioFiles, isEmpty);
      final run = await _stored(h, runId);
      expect((run.state, run.filesFound), ('needs_folder', 3));
    });

    test('the files that cannot be read are counted as found and left '
        'out', () async {
      final h = await _harness();
      final root = _music(h);
      File('${root.path}/a.flac').writeAsStringSync('a');
      final runId = await _run(h, root, state: UploadRunState.needsFolder);

      final (walk, run) = await IOOverrides.runWithIOOverrides(() async {
        final walk = await h.manager.continueFolderRun(runId, root.path);
        return (walk!, await _prepared(h, runId));
      }, _Locked(root.path));

      expect(walk.unreadableFolders, 1);
      expect(walk.unreadablePaths, [
        '${root.path}/b.flac',
        '${root.path}/c.flac',
      ]);
      expect((run.filesFound, run.filesPrepared, run.leftOut), (3, 3, 2));
    });

    test('a file the upload already holds is not told as left out when it '
        'cannot be read', () async {
      final h = await _harness();
      final root = _music(h);
      File('${root.path}/a.flac').writeAsStringSync('a');
      final runId = await _run(h, root, state: UploadRunState.needsFolder);
      await _files(h, runId, ['imported'], folder: root.path, names: ['c']);

      final (walk, run) = await IOOverrides.runWithIOOverrides(() async {
        final walk = await h.manager.continueFolderRun(runId, root.path);
        return (walk!, await _prepared(h, runId));
      }, _Locked(root.path));

      expect(walk.unreadablePaths, ['${root.path}/b.flac']);
      expect((run.filesFound, run.filesPrepared, run.leftOut), (3, 3, 1));
    });
  });
}

void _limitTests() {
  group('at the storage limit', () {
    test('Cancel ends what is still to send and keeps the count of files not '
        'uploaded', () async {
      final h = await _harness();
      await seedUploadRun(
        h.db,
        runId: 'r',
        bindingToken: h.token,
        state: UploadRunState.stoppedAtLimit,
        notSentLimit: 4,
      );
      await _files(h, 'r', ['allocated', 'receiving', 'imported']);

      await h.manager.cancelRun('r');

      final run = await _stored(h, 'r');
      expect((run.state, run.notSentLimit), ('stopped_at_limit', 4));
      final files = await h.store.forRun(h.token, 'r');
      expect(
        {for (final f in files) f.displayName: f.state.wireName},
        {
          'f0.flac': 'cancelling',
          'f1.flac': 'cancelling',
          'f2.flac': 'imported',
        },
      );
    });

    test('an upload offers Cancel while it has files to send, and then there '
        'is nothing left to cancel', () {
      final sends = uploadRun(
        'r',
        state: UploadRunState.stoppedAtLimit,
        queued: 2,
      );
      final sent = uploadRun(
        'r',
        state: UploadRunState.stoppedAtLimit,
        imported: 2,
      );
      final ended = uploadRun(
        'r',
        state: UploadRunState.stoppedAtLimit,
        queued: 2,
        serverNeeds: 0,
        filesFound: 2,
      );

      expect((sends.offersCancel, sends.nothingLeftToCancel), (true, false));
      expect((sent.offersCancel, sent.nothingLeftToCancel), (false, true));
      expect(ended.nothingLeftToCancel, isTrue);
    });
  });
}

void _offerTests() {
  test('an upload offers Dismiss once it ended with files over the limit and '
      'none to review', () {
    const stopped = UploadRunState.stoppedAtLimit;
    final runs = [
      uploadRun('ended', state: stopped, notSentLimit: 4, imported: 1),
      uploadRun('sending', state: stopped, notSentLimit: 4, queued: 1),
      uploadRun('review', state: stopped, notSentLimit: 4, forReview: 1),
      uploadRun('under', state: UploadRunState.done, imported: 1),
    ];

    expect(
      [
        for (final run in runs)
          if (run.offersDismiss) run.runId,
      ],
      ['ended'],
    );
  });
}

void main() {
  _restartTests();
  _continueTests();
  _limitTests();
  _offerTests();
}
