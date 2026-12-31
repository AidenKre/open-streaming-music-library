import 'dart:io';

import 'package:path/path.dart' as p;

/// The folder under the app's files folder that holds the downloads.
const downloadsFolderName = 'tracks';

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
