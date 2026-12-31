import 'dart:async';

import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:path/path.dart' as p;

/// Answers queued real file paths, or selections, instead of a native panel.
class FakeUploadSourcePicker implements UploadSourcePicker {
  /// Queues one selection: the next [pick] answers these files.
  void enqueue(List<String> paths) => _queue.add(() => _openPaths(paths));

  /// Queues one selection of files that need not be on disk.
  void enqueueSelection(
    List<FileUploadSource> sources, {
    List<String> unavailable = const [],
  }) => _queue.add(
    () async => UploadSelection(sources: sources, unavailable: unavailable),
  );

  final _queue = <Future<UploadSelection> Function()>[];

  /// While set, every panel stays open until it completes.
  Completer<void>? gate;

  Future<UploadSelection> _next() async {
    _picks++;
    final selection = _queue.isEmpty ? null : _queue.removeAt(0);
    await gate?.future;
    return selection == null
        ? const UploadSelection(sources: [], unavailable: [])
        : await selection();
  }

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
    await gate?.future;
    return _folderQueue.isEmpty ? null : _folderQueue.removeAt(0);
  }

  /// Picks made so far.
  int get picks => _picks;

  /// Like [pick], but only the first file of the queued selection is used.
  @override
  Future<UploadSelection> pickOne() async {
    final selection = await _next();
    return UploadSelection(
      sources: [...selection.sources.take(1)],
      unavailable: selection.sources.isEmpty
          ? [...selection.unavailable.take(1)]
          : const [],
    );
  }

  @override
  Future<UploadSelection> pick() => _next();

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
