/// Shows a file of this device in its folder, in the computer's own file
/// manager. Where a file lies is private to the device: nothing here sends or
/// logs it.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:frontend/services/capabilities.dart';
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
  });

  /// To the macOS runner. `markFile` and `openFolder` take a path and answer
  /// whether Finder did it.
  @visibleForTesting
  static const channel = MethodChannel('osml/file_location');

  @override
  Future<ShowFileAnswer> show(String path) => throw UnimplementedError();
}

final fileLocationProvider = Provider<FileLocation>(
  (ref) => NativeFileLocation(capabilities: ref.read(capabilitiesProvider)),
);
