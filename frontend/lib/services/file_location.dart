/// Shows a file of this device in its folder, in the computer's own file
/// manager. Where a file lies is private to the device: nothing here sends or
/// logs it.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod/riverpod.dart';

/// What the person sees after asking for a file.
enum ShowFileAnswer {
  /// The file's folder, with the file marked.
  fileMarked,

  /// The file's folder only.
  folderOpened,

  /// Nothing.
  notOpened,
}

abstract interface class FileLocation {
  /// Opens the folder of the file at [path], a full path, with the file
  /// marked. Never throws.
  Future<ShowFileAnswer> show(String path);
}

/// [FileLocation] over the file manager of this computer.
class NativeFileLocation implements FileLocation {
  NativeFileLocation({
    required Capabilities capabilities,
    Future<ProcessResult> Function(String executable, List<String> arguments)?
    runProcess,
    Future<bool> Function(String path)? exists,
  }) : _capabilities = capabilities,
       _runProcess = runProcess ?? Process.run,
       _exists = exists ?? _isOnDisk;

  static Future<bool> _isOnDisk(String path) async =>
      await FileSystemEntity.type(path) != FileSystemEntityType.notFound;

  /// To the macOS runner. `markFile` and `openFolder` take a path and answer
  /// whether Finder did it.
  @visibleForTesting
  static const channel = MethodChannel('osml/file_location');

  /// `xdg-open` reports a failure sooner than this. On a desktop it does not
  /// know, it ends only with the file manager.
  static const _openLimit = Duration(seconds: 3);

  final Capabilities _capabilities;
  final Future<ProcessResult> Function(String, List<String>) _runProcess;
  final Future<bool> Function(String) _exists;

  @override
  Future<ShowFileAnswer> show(String path) async {
    final manager = _capabilities.fileManager;
    if (manager == null) return ShowFileAnswer.notOpened;
    if (await _succeeds(_markFile(manager, path))) {
      return ShowFileAnswer.fileMarked;
    }
    final paths = switch (manager) {
      FileManager.explorer => p.windows,
      FileManager.finder || FileManager.freedesktop => p.posix,
    };
    if (await _succeeds(_openFolder(manager, paths.dirname(path)))) {
      return ShowFileAnswer.folderOpened;
    }
    return ShowFileAnswer.notOpened;
  }

  /// An error may hold the path, so it goes no further than this.
  static Future<bool> _succeeds(Future<bool> attempt) async {
    try {
      return await attempt;
    } on Object {
      return false;
    }
  }

  Future<bool> _markFile(FileManager manager, String path) async =>
      switch (manager) {
        FileManager.finder => await _askFinder('markFile', path),
        FileManager.explorer => await _startExplorer(path, mark: true),
        FileManager.freedesktop =>
          await _exists(path) &&
              await _run('dbus-send', [
                '--session',
                // Without it the exit code is 0 whatever happens.
                '--print-reply',
                '--dest=org.freedesktop.FileManager1',
                '/org/freedesktop/FileManager1',
                'org.freedesktop.FileManager1.ShowItems',
                'array:string:${_uriInList(path)}',
                'string:',
              ]),
      };

  /// `dbus-send` starts the next entry of an array at a comma.
  static String _uriInList(String path) =>
      Uri.file(path, windows: false).toString().replaceAll(',', '%2C');

  Future<bool> _openFolder(FileManager manager, String folder) async =>
      switch (manager) {
        FileManager.finder => await _askFinder('openFolder', folder),
        FileManager.explorer => await _startExplorer(folder, mark: false),
        FileManager.freedesktop =>
          await _exists(folder) &&
              await _run('xdg-open', [
                folder,
              ]).timeout(_openLimit, onTimeout: () => true),
      };

  /// The sandbox may hide [path] from the app, so only Finder can tell whether
  /// it is there.
  static Future<bool> _askFinder(String method, String path) async =>
      await channel.invokeMethod<bool>(method, path) ?? false;

  Future<bool> _run(String executable, List<String> arguments) async =>
      (await _runProcess(executable, arguments)).exitCode == 0;

  /// Explorer opens some other folder for a path it cannot use and its exit
  /// code never says so, so the path is checked here.
  Future<bool> _startExplorer(String path, {required bool mark}) async {
    // It splits its arguments at a comma outside quotes, and Dart quotes only
    // an argument with a space (a Windows path holds no tab and no quote).
    if (path.contains(',') && !path.contains(' ')) return false;
    if (!await _exists(path)) return false;
    await _runProcess('explorer.exe', [if (mark) '/select,', path]);
    return true;
  }
}

final fileLocationProvider = Provider<FileLocation>(
  (ref) => NativeFileLocation(capabilities: ref.read(capabilitiesProvider)),
);
