import 'dart:io';

import 'package:frontend/services/capabilities.dart';
import 'package:path_provider/path_provider.dart';

/// The folder function for the downloads (`tracks/`) and stored covers
/// (`cover_art/`). A reset empties that folder, so where the documents
/// folder is the person's own it is the app's support folder (where the
/// database is).
Future<Directory> Function() appFilesDirectoryFor(Capabilities capabilities) =>
    capabilities.documentsFolderIsPrivate
    ? getApplicationDocumentsDirectory
    : getApplicationSupportDirectory;
