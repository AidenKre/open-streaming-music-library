import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:path/path.dart' as p;

/// Answers queued real file paths instead of a native panel.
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
