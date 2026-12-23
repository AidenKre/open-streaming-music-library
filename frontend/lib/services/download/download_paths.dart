import 'dart:io';

import 'package:drift/drift.dart';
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

/// What a row stores for the download at [path]: its file name. An older row
/// holds the full path, in a files folder that may have moved since, and reads
/// as the same name. Any other path is kept as it is, so the clean-up still
/// sees that it is not the app's.
String storedDownload(String path) =>
    p.isAbsolute(path) && p.basename(p.dirname(path)) == downloadsFolderName
    ? p.basename(path)
    : path;

/// Whether two stored values or paths mean one download.
bool sameDownload(String a, String b) => storedDownload(a) == storedDownload(b);

bool _isFileName(String value) => p.basename(value) == value;

/// Where [stored] is now, in the [downloads] folder.
String downloadFileIn(String downloads, String stored) {
  final value = storedDownload(stored);
  return _isFileName(value) ? p.join(downloads, value) : value;
}

/// [downloadFileIn] under the app's [filesFolder], asked only when needed.
Future<String> downloadFile(
  Future<Directory> Function() filesFolder,
  String stored,
) async {
  final value = storedDownload(stored);
  if (!_isFileName(value)) return value;
  return p.join((await filesFolder()).path, downloadsFolderName, value);
}

Future<bool> downloadExists(
  Future<Directory> Function() filesFolder,
  String stored,
) async => File(await downloadFile(filesFolder, stored)).exists();

/// True where [column] stores the download at [path]: by its name, or in an
/// older row by a full path. The ranges hold every full path (`/…`, `C:\…`,
/// `\\…`) and no file name, so the index serves both.
Expression<bool> namesDownload(GeneratedColumn<String> column, String path) {
  final value = storedDownload(path);
  final same = column.equals(value);
  if (!_isFileName(value)) return same;
  final tails = [
    for (final s in const ['/', r'\']) '$s$downloadsFolderName$s$value',
  ];
  final tail = FunctionCallExpression<String>('substr', [
    column,
    Constant(-tails.first.runes.length),
  ]);
  Expression<bool> fullFrom(String low, String high) =>
      column.isBiggerOrEqualValue(low) &
      column.isSmallerThanValue(high) &
      tail.isIn(tails);
  return same | fullFrom('/', '0') | fullFrom('A', ']');
}
