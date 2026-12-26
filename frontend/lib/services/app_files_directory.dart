import 'dart:io';

import 'package:frontend/services/capabilities.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The folder function for the downloads (`tracks/`) and stored covers
/// (`cover_art/`). A reset empties that folder, so where the documents
/// folder is the person's own it is the app's support folder (where the
/// database is).
Future<Directory> Function() appFilesDirectoryFor(Capabilities capabilities) =>
    capabilities.documentsFolderIsPrivate
    ? getApplicationDocumentsDirectory
    : getApplicationSupportDirectory;

/// The folder of the downloads in [appFiles].
String downloadsFolderIn(Directory appFiles) => p.join(appFiles.path, 'tracks');

/// The folder function for files that may be lost, in a folder no other user
/// of the computer can read.
Future<Directory> Function() privateTemporaryDirectoryFor(
  Capabilities capabilities, {
  Future<Directory> Function() temporary = getTemporaryDirectory,
  Future<Directory> Function() applicationCache = getApplicationCacheDirectory,
}) => capabilities.temporaryFolderIsPrivate ? temporary : applicationCache;
