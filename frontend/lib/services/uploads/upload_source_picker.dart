/// Picking upload sources. The native picker is the one seam
/// tests fake (`file_selector`). Model code: nothing from `ui/`.
library;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:frontend/services/uploads/upload_source.dart';

/// What one pick produced: readable [sources] in the order picked, and the
/// display names of picked files that could not be opened.
class UploadSelection {
  const UploadSelection({required this.sources, required this.unavailable});
  final List<FileUploadSource> sources;
  final List<String> unavailable;

  /// Nothing picked (the panel was cancelled).
  bool get isEmpty => sources.isEmpty && unavailable.isEmpty;
}

/// Lets the user pick files to upload.
abstract interface class UploadSourcePicker {
  Future<UploadSelection> pick();

  /// Like [pick], but the panel lets the person choose one file only.
  Future<UploadSelection> pickOne();

  /// The folder the person picked in the system's folder panel: its path, or
  /// null when the panel was cancelled.
  Future<String?> pickFolder();
}

/// The platform's file panel through `file_selector` (multiple files, no
/// type filter: the server probes the content; names are hints).
class NativeUploadSourcePicker implements UploadSourcePicker {
  NativeUploadSourcePicker({
    Future<List<fs.XFile>> Function()? openFiles,
    Future<fs.XFile?> Function()? openFile,
    Future<String?> Function()? getDirectoryPath,
  }) : _openFiles = openFiles ?? (() => fs.openFiles()),
       _openFile = openFile ?? (() => fs.openFile()),
       _getDirectoryPath = getDirectoryPath ?? (() => fs.getDirectoryPath());

  final Future<List<fs.XFile>> Function() _openFiles;
  final Future<fs.XFile?> Function() _openFile;
  final Future<String?> Function() _getDirectoryPath;

  @override
  Future<String?> pickFolder() => _getDirectoryPath();

  @override
  Future<UploadSelection> pickOne() async {
    final file = await _openFile();
    return _open(file == null ? const [] : [file]);
  }

  @override
  Future<UploadSelection> pick() async => _open(await _openFiles());

  Future<UploadSelection> _open(List<fs.XFile> files) async {
    final sources = <FileUploadSource>[];
    final unavailable = <String>[];
    for (final file in files) {
      try {
        sources.add(
          await FileUploadSource.open(file.path, displayName: file.name),
        );
      } on UploadSourceUnavailable {
        unavailable.add(file.name);
      }
    }
    return UploadSelection(sources: sources, unavailable: unavailable);
  }
}

/// A FAKE picker: answers queued real file paths instead of a native panel.
/// For tests only; never the default.
class FakeUploadSourcePicker implements UploadSourcePicker {
  /// Queues one selection: the next [pick] answers these files.
  void enqueue(List<String> paths) => _queue.add(List.of(paths));

  final _queue = <List<String>>[];
  int _picks = 0;

  /// Queues the next folder answer (null: the panel was cancelled).
  void enqueueFolder(String? path) => _folderQueue.add(path);

  final _folderQueue = <String?>[];
  int _folderPicks = 0;

  /// Folder picks made so far.
  int get folderPicks => _folderPicks;

  @override
  Future<String?> pickFolder() async {
    _folderPicks++;
    return _folderQueue.isEmpty ? null : _folderQueue.removeAt(0);
  }

  /// Picks made so far.
  int get picks => _picks;

  /// Like [pick], but only the first path of the queued selection is used.
  @override
  Future<UploadSelection> pickOne() async {
    _picks++;
    final paths = _queue.isEmpty ? const <String>[] : _queue.removeAt(0);
    return _openPaths(paths.take(1));
  }

  @override
  Future<UploadSelection> pick() async {
    _picks++;
    final paths = _queue.isEmpty ? const <String>[] : _queue.removeAt(0);
    return _openPaths(paths);
  }

  Future<UploadSelection> _openPaths(Iterable<String> paths) async {
    final sources = <FileUploadSource>[];
    final unavailable = <String>[];
    for (final path in paths) {
      try {
        sources.add(await FileUploadSource.open(path));
      } on UploadSourceUnavailable {
        unavailable.add(p.basename(path));
      }
    }
    return UploadSelection(sources: sources, unavailable: unavailable);
  }
}

/// The scope's picker; override with [FakeUploadSourcePicker] to inject.
final uploadSourcePickerProvider = Provider<UploadSourcePicker>(
  (ref) => NativeUploadSourcePicker(),
);
