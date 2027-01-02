// The covers of the server are cached where no other user of the computer can
// read them or be in the way: on Linux the temporary folder is shared by all.
import 'dart:io';

import 'package:file/memory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_files_directory.dart';
import 'package:frontend/services/cover_cache.dart';

import '../helpers/devices.dart';

void main() {
  for (final (name, device, folder, place) in [
    (
      'linux',
      linuxDevice,
      '/home/me/.cache/app/libCachedImageData',
      'the folder of the app',
    ),
    ('macOS', macDevice, '/tmp/libCachedImageData', 'the temporary folder'),
    (
      'windows',
      windowsDevice,
      '/tmp/libCachedImageData',
      'the temporary folder',
    ),
    ('iOS', iPhoneDevice, '/tmp/libCachedImageData', 'the temporary folder'),
    (
      'android',
      androidDevice,
      '/tmp/libCachedImageData',
      'the temporary folder',
    ),
  ]) {
    test('on $name the covers are cached in $place', () async {
      final disk = MemoryFileSystem();
      final covers = CoverFolder(
        privateTemporaryDirectoryFor(
          device,
          temporary: () async => Directory('/tmp'),
          applicationCache: () async => Directory('/home/me/.cache/app'),
        ),
        disk: disk,
      );

      final cover = await covers.createFile('a.jpg');
      await cover.writeAsBytes([1, 2]);

      expect(disk.file('$folder/a.jpg').readAsBytesSync(), [1, 2]);

      // The system may empty the folder while the app runs.
      disk.directory(folder).deleteSync(recursive: true);
      await (await covers.createFile('b.jpg')).writeAsBytes([3]);
      expect(disk.file('$folder/b.jpg').existsSync(), isTrue);
    });
  }
}
