// Eviction on a full cache: loads that run at once, and a picture whose file
// is already gone. Files and index are in memory, as in cover_cache_test.
import 'package:file/file.dart' as fs;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/cover_cache.dart';

import '../helpers/memory_cover_cache.dart';

const _limit = 100;

String _url(int id) => 'http://s/cover_art/$id';

CoverDiskCache _open(MemoryCoverFiles files, MemoryCoverIndex index) =>
    CoverDiskCache(
      Config(
        'covers',
        repo: index,
        fileSystem: files,
        fileService: FakeCoverServer(),
      ),
      limitBytes: _limit,
    );

void main() {
  _concurrentTests();
  _missingFileTests();
}

void _concurrentTests() {
  group('loads at once on a full cache', () {
    test('all succeed and the cache stays under its limit', () async {
      final files = MemoryCoverFiles();
      final cache = _open(files, MemoryCoverIndex());
      await cache.getSingleFile(_url(1));
      await cache.getSingleFile(_url(2));
      await pumpEventQueue();

      await Future.wait([
        for (var id = 3; id <= 8; id++) cache.getSingleFile(_url(id)),
      ]);
      await pumpEventQueue();

      final size = await cache.sizeInBytes();
      expect(size, lessThanOrEqualTo(_limit));
      expect(files.bytes, size);
    });

    test('keep their own pictures when Clear runs alongside them', () async {
      final files = MemoryCoverFiles();
      final cache = _open(files, MemoryCoverIndex());
      await cache.getSingleFile(_url(1));
      await cache.getSingleFile(_url(2));
      await pumpEventQueue();

      await Future.wait([
        for (var id = 3; id <= 6; id++) cache.getSingleFile(_url(id)),
        cache.clear(),
        for (var id = 7; id <= 9; id++) cache.getSingleFile(_url(id)),
      ]);
      await pumpEventQueue();

      final size = await cache.sizeInBytes();
      expect(size, lessThanOrEqualTo(_limit));
      expect(files.bytes, size);
    });
  });
}

void _missingFileTests() {
  group('a picture whose file is already gone', () {
    test('is dropped on eviction without failing the load', () async {
      final files = MemoryCoverFiles();
      final cache = _open(files, MemoryCoverIndex());
      await cache.getSingleFile(_url(1));
      await cache.getSingleFile(_url(2));
      await pumpEventQueue();
      for (final file in files.disk.directory('/covers').listSync()) {
        if (file is fs.File) file.deleteSync();
      }

      await cache.getSingleFile(_url(3));
      await cache.getSingleFile(_url(4));
      await cache.getSingleFile(_url(5));
      await pumpEventQueue();

      expect(await cache.sizeInBytes(), 80);
      expect(files.bytes, 80);
      expect(await cache.getFileFromCache(_url(1)), isNull);
    });
  });
}
