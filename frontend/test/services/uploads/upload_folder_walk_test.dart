// The folder walk of "Add folder": a folder and its subfolders without
// following links, audio files kept by name, hidden entries and archives
// ignored, everything else counted for the sheet's line only.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/uploads_notices.dart';
import 'package:path/path.dart' as p;

import '../../helpers/upload_manager_harness.dart';

/// An audio-named file that can be statted but not opened, as one the device
/// may not read (a stat needs only the folder's permission).
class _UnopenableFile extends Fake implements File {
  _UnopenableFile(this.path, this._stat);

  @override
  final String path;
  final FileStat _stat;

  @override
  Future<FileStat> stat() async => _stat;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      throw const FileSystemException('open error');
}

void _leftOutTests() {
  test('ZIP files are counted apart from other archives and told with Add '
      'files, and a file that is gone is unreadable', () async {
    final root = await Directory.systemTemp.createTemp('osml_folder_zips_');
    addTearDown(() => root.delete(recursive: true));
    File named(String name) => File(p.join(root.path, name));
    final zips = [
      for (var i = 0; i < 11; i++) named('album$i.zip'),
      named('LAST.ZIP'),
    ];
    final others = [named('a.tar.gz'), named('b.rar')];
    for (final file in [...zips, ...others]) {
      await file.writeAsBytes([1]);
    }
    final gone = named('gone.mp3');

    final result = await FolderWalk(
      audioExtensions: ['mp3'],
      lister: (dir) => Stream.fromIterable([...zips, ...others, gone]),
    ).walk(root);

    expect(result.audioFiles, isEmpty);
    expect(result.bytesFound, 0);
    expect(result.unreadablePaths, [gone.path]);
    expect(result.withUnreadable(const []).zipFilesSkipped, 12);
    expect(
      [for (final kind in FolderLeftOut.values) ?kind.textOf(result)],
      [
        "1 audio file couldn't be read and is not included.",
        '12 ZIP files are not included. You can add them with Add files.',
        '2 archives are not included.',
      ],
    );
    expect(
      noReadableAudioNotice('Albums', result.withUnreadable(const [])).title,
      'No audio files in Albums. 12 ZIP files are not included. You can add '
      'them with Add files. 2 archives are not included.',
    );
    expect(
      FolderLeftOut.zipFiles.textOf(
        const FolderWalkResult(
          audioFiles: [],
          bytesFound: 0,
          otherFiles: 0,
          zipFilesSkipped: 1,
        ),
      ),
      '1 ZIP file is not included. You can add it with Add files.',
    );
  });
}

void main() {
  _leftOutTests();
  late Directory root;
  late Directory outside;

  setUp(() async {
    final base = await Directory.systemTemp.createTemp('osml_folder_walk_');
    root = await Directory(p.join(base.path, 'Music')).create();
    outside = await Directory(p.join(base.path, 'outside')).create();
  });

  tearDown(() async {
    final base = root.parent;
    if (await base.exists()) await base.delete(recursive: true);
  });

  Future<File> write(String relative, int bytes, {Directory? under}) async {
    final file = File(p.join((under ?? root).path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List<int>.filled(bytes, 1));
    return file;
  }

  /// A lister that fails the way an unreadable folder does: it yields
  /// [beforeError], then throws a [FileSystemException] at exactly [path];
  /// every other folder is listed as the walk's own default lists it.
  Stream<FileSystemEntity> Function(Directory) listWithFailureAt(
    String path, {
    List<FileSystemEntity> beforeError = const [],
  }) {
    return (dir) async* {
      if (dir.path == path) {
        yield* Stream.fromIterable(beforeError);
        throw const FileSystemException('read error');
      }
      yield* dir.list(followLinks: false);
    };
  }

  List<String> names(FolderWalkResult r) =>
      r.audioFiles.map((f) => p.relative(f.path, from: root.path)).toList()
        ..sort();

  test('with extensions [flac] only flac files are kept', () async {
    await write('a.mp3', 1);
    await write('b.flac', 1);
    await write('deep/c.flac', 1);

    final result = await FolderWalk(audioExtensions: ['flac']).walk(root);

    expect(names(result), ['b.flac', 'deep/c.flac']);
    expect(result.otherFiles, 1);
  });

  test('bytesFound is the sum of the kept files lengths', () async {
    await write('a.mp3', 10);
    await write('sub/b.flac', 25);
    await write('cover.jpg', 1000);

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
    ).walk(root);

    expect(result.bytesFound, 35);
  });

  test('each kept file records its size and modification time from the one '
      'stat of the walk', () async {
    final a = await write('a.mp3', 10);
    final b = await write('sub/b.flac', 25);

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
    ).walk(root);

    for (final file in [a, b]) {
      final stat = file.statSync();
      final kept = result.audioFileStats[file.path];
      expect(kept, isNotNull, reason: p.basename(file.path));
      expect(kept!.size, stat.size);
      expect(kept.mtimeMs, stat.modified.millisecondsSinceEpoch);
    }
    expect(result.audioFileStats, hasLength(2));
  });

  test('cover.jpg and notes.txt are counted as other files', () async {
    await write('a.mp3', 1);
    await write('cover.jpg', 1);
    await write('sub/notes.txt', 1);

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
    ).walk(root);

    expect(result.audioFiles.length, 1);
    expect(result.otherFiles, 2);
  });

  test(
    'hidden files and everything under a hidden folder are not counted',
    () async {
      await write('a.mp3', 1);
      await write('.hidden.mp3', 1);
      await write('._a.mp3', 1);
      await write('.hiddenfolder/b.mp3', 1);
      await write('.hiddenfolder/deep/c.mp3', 1);
      await write('.hiddenfolder/readme.txt', 1);
      await write('.DS_Store', 1);

      final result = await FolderWalk(
        audioExtensions: listedAudioKinds,
      ).walk(root);

      expect(names(result), ['a.mp3']);
      expect(result.otherFiles, 0);
    },
  );

  test('archives are ignored, and counted apart', () async {
    await write('a.mp3', 1);
    await write('.x.zip', 1);
    await write('a.zip', 1);
    await write('b.tar', 1);
    await write('c.tar.gz', 1);
    await write('d.TGZ', 1);
    await write('e.rar', 1);

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
    ).walk(root);

    expect(names(result), ['a.mp3']);
    expect(result.otherFiles, 0);
    expect((result.zipFilesSkipped, result.archivesSkipped), (1, 4));
  });

  test(
    'a link to a folder outside is not followed and its sentinel is not found',
    () async {
      await write('a.mp3', 1);
      await write('sentinel.mp3', 7, under: outside);
      await Link(p.join(root.path, 'linked')).create(outside.path);

      final result = await FolderWalk(
        audioExtensions: listedAudioKinds,
      ).walk(root);

      expect(names(result), ['a.mp3']);
      expect(result.bytesFound, 1);
      expect(result.otherFiles, 0);
      expect(result.linksSkipped, 1);
    },
    skip: Platform.isWindows ? 'links need rights on Windows' : false,
  );

  test(
    'a link to an audio file is not kept',
    () async {
      await write('a.mp3', 1);
      final target = await write('target.mp3', 5, under: outside);
      await Link(p.join(root.path, 'alias.mp3')).create(target.path);

      final result = await FolderWalk(
        audioExtensions: listedAudioKinds,
      ).walk(root);

      expect(names(result), ['a.mp3']);
      expect(result.otherFiles, 0);
      expect(result.linksSkipped, 1);
    },
    skip: Platform.isWindows ? 'links need rights on Windows' : false,
  );

  test(
    'stopped returning true ends the walk with what was found before',
    () async {
      await write('a.mp3', 1);
      await write('b.mp3', 1);
      await write('c.mp3', 1);
      await write('d.mp3', 1);

      var calls = 0;
      final stopped = await FolderWalk(
        audioExtensions: listedAudioKinds,
      ).walk(root, stopped: () => ++calls > 2);
      final whole = await FolderWalk(
        audioExtensions: listedAudioKinds,
      ).walk(root);

      expect(whole.audioFiles.length, 4);
      expect(stopped.audioFiles.length, lessThan(4));
      expect(stopped.bytesFound, stopped.audioFiles.length);
    },
  );

  test(
    'onProgress is told the audio files found so far after each folder',
    () async {
      await write('a.mp3', 1);
      await write('b.mp3', 1);
      await write('sub/c.mp3', 1);

      final told = <int>[];
      await FolderWalk(
        audioExtensions: listedAudioKinds,
      ).walk(root, onProgress: told.add);

      expect(told, [2, 3]);
    },
  );

  test('stopped true at once finds nothing', () async {
    await write('a.mp3', 1);

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
    ).walk(root, stopped: () => true);

    expect(result.audioFiles, isEmpty);
    expect(result.bytesFound, 0);
    expect(result.otherFiles, 0);
  });

  test('a root that does not exist throws UploadSourceUnavailable', () async {
    await expectLater(
      FolderWalk(
        audioExtensions: listedAudioKinds,
      ).walk(Directory(p.join(root.path, 'missing'))),
      throwsA(isA<UploadSourceUnavailable>()),
    );
  });

  test('a root that is a file throws UploadSourceUnavailable', () async {
    final file = await write('a.mp3', 1);

    await expectLater(
      FolderWalk(audioExtensions: listedAudioKinds).walk(Directory(file.path)),
      throwsA(isA<UploadSourceUnavailable>()),
    );
  });

  test(
    'files come in name order, folders after their parent in name order',
    () async {
      // A listing in reverse name order: the file system's order must not
      // decide the order of selection, review and transfer.
      await write('z/2.mp3', 1);
      await write('z/1.mp3', 1);
      await write('m/1.mp3', 1);
      await write('c.mp3', 1);
      await write('b.mp3', 1);
      await write('a.mp3', 1);

      final result = await FolderWalk(
        audioExtensions: listedAudioKinds,
        lister: (dir) async* {
          final listed = await dir.list(followLinks: false).toList();
          listed.sort((a, b) => b.path.compareTo(a.path));
          yield* Stream.fromIterable(listed);
        },
      ).walk(root);

      expect(
        result.audioFiles
            .map((f) => p.relative(f.path, from: root.path))
            .toList(),
        ['a.mp3', 'b.mp3', 'c.mp3', 'm/1.mp3', 'z/1.mp3', 'z/2.mp3'],
      );
    },
  );

  test('entries listed before a failing listing are kept', () async {
    await write('a.mp3', 1);
    final one = await write('sub/1.mp3', 1);
    final two = await write('sub/2.mp3', 1);
    await write('sub/3.mp3', 1);
    final sub = Directory(p.join(root.path, 'sub'));

    final walk = FolderWalk(
      audioExtensions: listedAudioKinds,
      lister: listWithFailureAt(sub.path, beforeError: [one, two]),
    );
    final result = await walk.walk(root);

    expect(names(result), ['a.mp3', 'sub/1.mp3', 'sub/2.mp3']);
    expect(result.bytesFound, 3);
  });

  test('a root whose listing fails part-way still throws', () async {
    final one = await write('a.mp3', 1);
    final walk = FolderWalk(
      audioExtensions: listedAudioKinds,
      lister: listWithFailureAt(root.path, beforeError: [one]),
    );

    await expectLater(walk.walk(root), throwsA(isA<UploadSourceUnavailable>()));
  });

  test(
    'an unreadable subfolder is skipped and not counted; the rest is found',
    () async {
      await write('a.mp3', 1);
      await write('locked/b.mp3', 1);
      await write('locked/c.txt', 1);
      await write('open/d.mp3', 1);

      final result = await FolderWalk(
        audioExtensions: listedAudioKinds,
        lister: listWithFailureAt(p.join(root.path, 'locked')),
      ).walk(root);

      expect(names(result), ['a.mp3', 'open/d.mp3']);
      expect(result.otherFiles, 0);
      expect(result.unreadableFolders, 1);
    },
  );

  test('a subfolder listed in part counts as one unreadable folder', () async {
    final one = await write('sub/1.mp3', 1);
    final sub = Directory(p.join(root.path, 'sub'));

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
      lister: listWithFailureAt(sub.path, beforeError: [one]),
    ).walk(root);

    expect(names(result), ['sub/1.mp3']);
    expect(result.unreadableFolders, 1);
  });

  test('an audio file that cannot be opened is counted, not kept', () async {
    final good = await write('a.mp3', 1);
    final statSource = await write('stat-source.txt', 1, under: outside);
    final bad = _UnopenableFile(
      p.join(root.path, 'b.mp3'),
      FileStat.statSync(statSource.path),
    );

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
      lister: (dir) => Stream.fromIterable([good, bad]),
    ).walk(root);

    expect(names(result), ['a.mp3']);
    expect(result.bytesFound, 1);
    expect(result.unreadableAudioFiles, 1);
    expect(result.unreadableFolders, 0);
    expect(result.linksSkipped, 0);
  });

  test('a walk that skipped nothing reports all three counts as 0', () async {
    await write('a.mp3', 1);
    await write('sub/b.mp3', 1);

    final result = await FolderWalk(
      audioExtensions: listedAudioKinds,
    ).walk(root);

    expect(result.unreadableFolders, 0);
    expect(result.unreadableAudioFiles, 0);
    expect(result.linksSkipped, 0);
  });
}
