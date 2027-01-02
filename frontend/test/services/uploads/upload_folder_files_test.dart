// The files of a folder that is uploaded, when one of them cannot be opened.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/upload_manager_harness.dart';

/// A folder of three files, the second of which cannot be opened.
typedef _Folder = ({String path, FolderWalkResult walk, UploadHarness h});

Future<_Folder> _folder() async {
  final h = await UploadHarness.create();
  addTearDown(h.dispose);
  await h.manager.quiesce();
  h.openWalked = (path) async => path.endsWith('b.flac')
      ? throw const UploadSourceUnavailable()
      : await FileUploadSource.open(path);
  h.manager = h.build();
  final folder = Directory('${h.dir.path}/Music')..createSync();
  final files = [
    for (final name in ['c', 'b', 'a'])
      File('${folder.path}/$name.flac')..writeAsStringSync('content $name'),
  ];
  return (
    path: folder.path,
    walk: FolderWalkResult(audioFiles: files, bytesFound: 27, otherFiles: 0),
    h: h,
  );
}

Future<List<String>> _stored(UploadHarness h, String runId) async => [
  for (final intent in await h.store.forRun(h.token, runId)) intent.displayName,
]..sort();

void _firstUploadTests() {
  test('a file of three that cannot be opened is named as unreadable, and a '
      'first upload sends the other two', () async {
    final (:path, :walk, :h) = await _folder();

    final (:sources, :unreadable) = await walk.openAll(open: h.openWalked!);
    expect([for (final s in sources) s.displayName], ['c.flac', 'a.flac']);
    expect(unreadable, ['$path/b.flac']);

    final added = await h.manager.addFolder(path, walk, autoImport: false);
    expect(
      [for (final file in added.leftOut) (file.displayName, file.reason)],
      [('b.flac', LeftOutReason.unreadable)],
    );
    final run = (await h.runs.forBinding(h.token)).single;
    expect((run.filesFound, run.filesPrepared, run.leftOut), (3, 3, 1));
    expect(await _stored(h, run.runId), ['a.flac', 'c.flac']);
  });
}

void _continuedUploadTests() {
  test('a file that is gone once the folder is walked again is opened as the '
      'walk saw it, and the continued upload counts it as '
      'unreadable', () async {
    final (:path, walk: _, :h) = await _folder();
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.folder,
      label: 'Music',
      rootPath: path,
      autoImport: false,
      filesFound: 3,
      bytesFound: 27,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.needsFolder);

    final again = await h.manager.walkFolder(path);
    final (:sources, :unreadable) = await again.openAll(open: h.openWalked!);
    expect(
      [for (final s in sources) s.displayName],
      ['a.flac', 'b.flac', 'c.flac'],
    );
    expect(unreadable, isEmpty);

    final continued = await h.manager.continueFolderRun(
      run.runId,
      path,
      onProgress: (_) => File('$path/b.flac').deleteSync(),
    );
    expect(continued, isNotNull);
    final ended =
        (await h.runs
                .watchForBinding(h.token)
                .firstWhere(
                  (runs) => runs.single.state == UploadRunState.sending,
                ))
            .single;

    expect((ended.filesFound, ended.filesPrepared, ended.leftOut), (3, 3, 1));
    expect(await _stored(h, run.runId), ['a.flac', 'c.flac']);
  });
}

void main() {
  _firstUploadTests();
  _continuedUploadTests();
}
