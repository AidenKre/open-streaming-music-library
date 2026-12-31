import 'dart:io';

import 'package:frontend/services/storage/backup_exclusion.dart';
import 'package:path/path.dart' as p;

/// The folder under the app's files folder that holds the downloads.
const downloadsFolderName = 'tracks';

/// Makes the downloads [folder] and keeps it out of backup.
Future<void> makeDownloadsFolder(Directory folder) async {
  await folder.create(recursive: true);
  await excludeFromBackup(folder);
}

/// Keeps the downloads under [filesFolder] out of backup, if there are any.
Future<void> excludeDownloadsFromBackup(Directory filesFolder) async {
  final folder = Directory(p.join(filesFolder.path, downloadsFolderName));
  if (await folder.exists()) await excludeFromBackup(folder);
}

/// Where the download a row stores as [name] is, in the [downloads] folder.
String downloadFileIn(String downloads, String name) => p.join(downloads, name);

/// [downloadFileIn] under the app's [filesFolder].
Future<String> downloadFile(
  Future<Directory> Function() filesFolder,
  String name,
) async => downloadFileIn(
  p.join((await filesFolder()).path, downloadsFolderName),
  name,
);

Future<bool> downloadExists(
  Future<Directory> Function() filesFolder,
  String name,
) async => File(await downloadFile(filesFolder, name)).exists();
