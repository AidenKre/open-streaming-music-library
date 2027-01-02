/// Picking upload sources. Model code: nothing from `ui/`.
library;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:riverpod/riverpod.dart';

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
  }) : _openFiles = openFiles ?? (fs.openFiles),
       _openFile = openFile ?? (fs.openFile),
       _getDirectoryPath = getDirectoryPath ?? (fs.getDirectoryPath);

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

final uploadSourcePickerProvider = Provider<UploadSourcePicker>(
  (ref) => NativeUploadSourcePicker(),
);
