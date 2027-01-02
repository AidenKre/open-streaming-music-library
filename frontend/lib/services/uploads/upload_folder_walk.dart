/// Walking a picked folder for audio files. Model code: nothing from
/// `ui/`. Reads only; never sends or logs a path.
library;

import 'dart:io';

import 'package:frontend/models/byte_text.dart' show formatBytes;
import 'package:frontend/models/count_text.dart' show countText, formatCount;
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:path/path.dart' as p;

/// The line saying how many archives a folder walk left out.
String _archivesNotIncludedText(int n) => n == 1
    ? '1 archive is not included.'
    : '${formatCount(n)} archives are not included.';

/// Whether [name] is a ZIP file's, in any case.
bool isZipFileName(String name) => name.toLowerCase().endsWith('.zip');

/// The line saying how many ZIP files a folder walk left out, and where they
/// can be added.
String _zipFilesNotIncludedText(int n) => n == 1
    ? '1 ZIP file is not included. You can add it with Add files.'
    : '${formatCount(n)} ZIP files are not included. '
          'You can add them with Add files.';

/// How many files that are no audio files were left alone.
String otherFilesIgnoredText(int n) =>
    countText(n, '1 other file ignored', 'other files ignored');

/// The line while the folder [name] is read. [found]: the audio files so far,
/// null while unknown.
String folderReadText(String name, {required int? found}) => (found ?? 0) == 0
    ? 'Looking for audio files in $name…'
    : 'Looking for audio files in $name: ${formatCount(found!)} found';

/// What was found in the folder [name].
String folderFoundText(String name, FolderWalkResult walk) {
  final files = countText(
    walk.audioFiles.length,
    '1 audio file',
    'audio files',
  );
  // A heading that wraps takes 'in' along with the name.
  return '$files (${formatBytes(walk.bytesFound)}) in\u00a0$name';
}

const anotherFolderText =
    "This isn't the folder this upload was added from. Uploading it starts a "
    'new upload, and the waiting upload stays as it is.';

/// What a folder walk can leave out, in the order it is told.
enum FolderLeftOut {
  unreadableFolders,
  unreadableAudioFiles,
  links,
  zipFiles,
  archives,
  otherFiles;

  /// Whether it says that something could not be read, and not that it was
  /// left out on purpose.
  bool get isProblem => switch (this) {
    unreadableFolders || unreadableAudioFiles => true,
    links || zipFiles || archives || otherFiles => false,
  };

  /// Whether its line also says why a folder gave no audio file.
  bool get saysWhyNoAudio => switch (this) {
    zipFiles || archives => true,
    unreadableFolders || unreadableAudioFiles || links || otherFiles => false,
  };

  /// The line for those of [walk]; null when there are none.
  String? textOf(FolderWalkResult walk) {
    final n = switch (this) {
      unreadableFolders => walk.unreadableFolders,
      unreadableAudioFiles => walk.unreadableAudioFiles,
      links => walk.linksSkipped,
      zipFiles => walk.zipFilesSkipped,
      archives => walk.archivesSkipped,
      otherFiles => walk.otherFiles,
    };
    if (n <= 0) return null;
    final count = formatCount(n);
    return switch (this) {
      unreadableFolders =>
        n == 1
            ? "1 folder couldn't be read in full, "
                  'so not all of its files are included.'
            : "$count folders couldn't be read in full, "
                  'so not all of their files are included.',
      unreadableAudioFiles =>
        n == 1
            ? "1 audio file couldn't be read and is not included."
            : "$count audio files couldn't be read and are not included.",
      links =>
        n == 1
            ? '1 linked folder or file is not included.'
            : '$count linked folders or files are not included.',
      zipFiles => _zipFilesNotIncludedText(n),
      archives => _archivesNotIncludedText(n),
      otherFiles => otherFilesIgnoredText(n),
    };
  }
}

/// Names ending in one of these, in lower case, are archives that no upload
/// takes.
const _otherArchiveExtensions = ['.tar', '.tar.gz', '.tgz', '.rar'];

/// An audio file's size and modification time (UTC milliseconds), read by
/// the one stat of the walk.
typedef WalkedFileStat = ({int size, int mtimeMs});

/// What one walk found: the audio files, their total size, and how many other
/// (not hidden, not archive) files there were, for the sheet's line only. The
/// other fields count what the walk skipped, so the sheet can say so: a
/// non-root subfolder whose listing failed in whole or in part, an
/// audio-named file that is gone or could not be opened, every link (never
/// followed), and every ZIP file and other archive (not read).
class FolderWalkResult {
  const FolderWalkResult({
    required this.audioFiles,
    required this.bytesFound,
    required this.otherFiles,
    this.unreadableFolders = 0,
    this.unreadablePaths = const [],
    this.linksSkipped = 0,
    this.archivesSkipped = 0,
    this.zipFilesSkipped = 0,
    this.audioFileStats = const {},
  });

  /// What a walk of the folder at [folder] that found the audio files [names]
  /// gives.
  factory FolderWalkResult.named(
    String folder,
    List<String> names, {
    required int bytesFound,
    required int otherFiles,
    int unreadableFolders = 0,
  }) => FolderWalkResult(
    audioFiles: [for (final name in names) File(p.join(folder, name))],
    bytesFound: bytesFound,
    otherFiles: otherFiles,
    unreadableFolders: unreadableFolders,
  );

  final List<File> audioFiles;

  /// Each kept audio file's size and modification time by path; a file
  /// absent from it is opened when it is prepared.
  final Map<String, WalkedFileStat> audioFileStats;
  final int bytesFound;
  final int otherFiles;
  final int unreadableFolders;

  /// The audio files that could not be read or opened.
  final List<String> unreadablePaths;
  int get unreadableAudioFiles => unreadablePaths.length;
  final int linksSkipped;
  final int archivesSkipped;
  final int zipFilesSkipped;

  /// The files of an upload that is continued with this walk: those that
  /// cannot be read are of it and are left out.
  int get filesOfUpload => audioFiles.length + unreadablePaths.length;

  /// This walk with [paths] as its unreadable audio files.
  FolderWalkResult withUnreadable(List<String> paths) => FolderWalkResult(
    audioFiles: audioFiles,
    audioFileStats: audioFileStats,
    bytesFound: bytesFound,
    otherFiles: otherFiles,
    unreadableFolders: unreadableFolders,
    unreadablePaths: paths,
    linksSkipped: linksSkipped,
    archivesSkipped: archivesSkipped,
    zipFilesSkipped: zipFilesSkipped,
  );

  /// The source of each audio file, in the walk's order, and the paths of
  /// those that [open] could not open.
  Future<({List<FileUploadSource> sources, List<String> unreadable})> openAll({
    required Future<FileUploadSource> Function(String path) open,
  }) async {
    final sources = <FileUploadSource>[];
    final unreadable = <String>[];
    for (final file in audioFiles) {
      try {
        sources.add(await _sourceOf(file, open));
      } on UploadSourceUnavailable {
        unreadable.add(file.path);
      }
    }
    return (sources: sources, unreadable: unreadable);
  }

  /// The source of the walked [file]: from the size and time the walk recorded
  /// (no second stat before the run appears; a file changed since is caught
  /// by `unchangedSinceSelected`), else as [open] gives it.
  Future<FileUploadSource> _sourceOf(
    File file,
    Future<FileUploadSource> Function(String path) open,
  ) async {
    final stat = audioFileStats[file.path];
    if (stat == null) return open(file.path);
    return FileUploadSource(
      path: file.path,
      displayName: p.basename(file.path),
      length: stat.size,
      mtimeMs: stat.mtimeMs,
    );
  }
}

/// Whether the two folders are one: each resolved through its links, then
/// compared exactly; as given when either cannot be resolved.
bool isSameFolder(String picked, String root) {
  String? resolved(String path) {
    try {
      return Directory(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
  }

  final a = resolved(picked);
  final b = resolved(root);
  return a == null || b == null ? picked == root : a == b;
}

/// Walks a folder and its subfolders without following links.
class FolderWalk {
  FolderWalk({
    required List<String> audioExtensions,
    Stream<FileSystemEntity> Function(Directory dir)? lister,
  }) : _extensions = {for (final e in audioExtensions) e.toLowerCase()},
       _list = lister ?? ((dir) => dir.list(followLinks: false));

  final Set<String> _extensions;
  final Stream<FileSystemEntity> Function(Directory dir) _list;

  /// One folder is listed at a time, its entries taken in name order; an
  /// entry that cannot be listed or statted is skipped and counted in
  /// [FolderWalkResult.unreadableFolders] or
  /// [FolderWalkResult.unreadableAudioFiles] (also an audio file that cannot
  /// be opened for reading), a link is skipped and counted
  /// in [FolderWalkResult.linksSkipped], and a subfolder whose listing fails
  /// part-way keeps the entries read before the error. Only a root that does
  /// not exist, is not a folder or cannot be listed throws
  /// [UploadSourceUnavailable]. When [stopped] returns true the walk ends with
  /// what was found so far. [onProgress] is told the number of audio files
  /// found so far, once after each folder's entries.
  Future<FolderWalkResult> walk(
    Directory root, {
    bool Function()? stopped,
    void Function(int audioFound)? onProgress,
  }) async {
    final audio = <File>[];
    final stats = <String, WalkedFileStat>{};
    var bytes = 0;
    var other = 0;
    var unreadableFolders = 0;
    final unreadable = <String>[];
    var linksSkipped = 0;
    var archivesSkipped = 0;
    var zipFilesSkipped = 0;
    FolderWalkResult result() => FolderWalkResult(
      audioFiles: audio,
      audioFileStats: stats,
      bytesFound: bytes,
      otherFiles: other,
      unreadableFolders: unreadableFolders,
      unreadablePaths: unreadable,
      linksSkipped: linksSkipped,
      archivesSkipped: archivesSkipped,
      zipFilesSkipped: zipFilesSkipped,
    );
    final pending = <Directory>[root];
    var isRoot = true;
    while (pending.isNotEmpty) {
      if (stopped?.call() ?? false) break;
      final dir = pending.removeLast();
      final entries = <FileSystemEntity>[];
      try {
        await for (final entity in _list(dir)) {
          entries.add(entity);
        }
      } on FileSystemException {
        if (isRoot) throw const UploadSourceUnavailable();
        // The entries read before the error are kept.
        unreadableFolders++;
      }
      isRoot = false;
      // Name order, whatever order the file system lists in; subfolders
      // are walked after their parent, in name order.
      entries.sort(_byName);
      final subfolders = <Directory>[];
      for (final entity in entries) {
        if (stopped?.call() ?? false) {
          return result();
        }
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;
        if (entity is Link) {
          linksSkipped++;
          continue;
        }
        if (entity is Directory) {
          subfolders.add(entity);
          continue;
        }
        if (entity is! File) continue;
        final lower = name.toLowerCase();
        if (isZipFileName(name)) {
          zipFilesSkipped++;
          continue;
        }
        if (_otherArchiveExtensions.any(lower.endsWith)) {
          archivesSkipped++;
          continue;
        }
        final dot = lower.lastIndexOf('.');
        final extension = dot < 0 ? '' : lower.substring(dot + 1);
        if (_extensions.contains(extension)) {
          final stat = await entity.stat();
          // A stat does not throw: a file that is gone has no file type.
          if (stat.type != FileSystemEntityType.file) {
            unreadable.add(entity.path);
            continue;
          }
          // A stat needs only the folder's permission: open the file once
          // to know that it can be read at all.
          try {
            final handle = await entity.open();
            try {
              await handle.close();
            } on FileSystemException {
              // The file opened; a failed close does not drop it.
            }
          } on FileSystemException {
            unreadable.add(entity.path);
            continue;
          }
          bytes += stat.size;
          stats[entity.path] = (
            size: stat.size,
            mtimeMs: stat.modified.millisecondsSinceEpoch,
          );
          audio.add(entity);
        } else {
          other++;
        }
      }
      // The stack pops last-in first: pushed in reverse, popped in name order.
      pending.addAll(subfolders.reversed);
      onProgress?.call(audio.length);
    }
    return result();
  }

  static int _byName(FileSystemEntity a, FileSystemEntity b) {
    final x = p.basename(a.path);
    final y = p.basename(b.path);
    final folded = x.toLowerCase().compareTo(y.toLowerCase());
    return folded != 0 ? folded : x.compareTo(y);
  }
}
