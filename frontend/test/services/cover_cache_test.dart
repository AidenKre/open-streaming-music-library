// The cover disk cache: its byte limit, least-recently-used order, Clear and
// keys. Files, index and server are all in memory.
import 'dart:typed_data';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/memory_cover_cache.dart';

const _a = 'http://s/cover_art/1';
const _b = 'http://s/cover_art/2';
const _c = 'http://s/cover_art/3';

/// A cache of at most [limit] bytes; every picture from the server is 40.
class _Rig {
  _Rig({this.limit = 100, int Function(String url)? lengthOf})
    : server = FakeCoverServer(lengthOf: lengthOf) {
    cache = open();
  }

  final int limit;
  final FakeCoverServer server;
  final files = MemoryCoverFiles();
  final index = MemoryCoverIndex();
  late final CoverDiskCache cache;

  /// Another cache over the same files and index: the next run of the app.
  CoverDiskCache open() => CoverDiskCache(
    repo: index,
    fileSystem: files,
    fileService: server,
    limitBytes: limit,
  );

  Future<void> fetch(String url, [CoverDiskCache? from]) async {
    await (from ?? cache).getSingleFile(url);
    await pumpEventQueue();
  }

  Future<void> put(String url, int length) async {
    await cache.putFile(url, Uint8List(length), key: url);
    await pumpEventQueue();
  }

  Future<bool> holds(String key) async =>
      await cache.getFileFromCache(key) != null;
}

void main() {
  _limitTests();
  _earlierAndPutTests();
  _clearTests();
  _configTests();
  _keyTests();
}

void _limitTests() {
  group('the byte limit', () {
    test(
      'over it the least recently used picture goes, file and all',
      () async {
        final rig = _Rig();
        await rig.fetch(_a);
        await rig.fetch(_b);
        await rig.fetch(_a);
        expect(rig.server.urls, [_a, _b]);

        await rig.fetch(_c);

        expect(await rig.cache.sizeInBytes(), 80);
        expect(rig.files.bytes, 80);
        expect(await rig.holds(_b), isFalse);
        expect(await rig.holds(_a), isTrue);
        expect(await rig.holds(_c), isTrue);
      },
    );

    test('a read through getFileFromCache is a use too', () async {
      final rig = _Rig();
      await rig.fetch(_a);
      await rig.fetch(_b);
      expect(await rig.holds(_a), isTrue);
      await pumpEventQueue();

      await rig.fetch(_c);

      expect(await rig.holds(_b), isFalse);
      expect(await rig.holds(_a), isTrue);
    });

    test('the cache never holds more than it, whatever the sizes', () async {
      final lengths = [30, 50, 20, 70, 10, 90, 40];
      final rig = _Rig(
        lengthOf: (url) => lengths[int.parse(url.split('/').last)],
      );

      for (var i = 0; i < lengths.length; i++) {
        await rig.fetch('http://s/cover_art/$i');
        final size = await rig.cache.sizeInBytes();
        expect(size, lessThanOrEqualTo(100));
        expect(rig.files.bytes, size);
        expect(await rig.holds('http://s/cover_art/$i'), isTrue);
        await pumpEventQueue();
      }
    });
  });
}

void _earlierAndPutTests() {
  group('what counts against the limit', () {
    test('pictures kept from an earlier run', () async {
      final rig = _Rig();
      await rig.fetch(_a);
      await rig.fetch(_b);

      final next = rig.open();
      expect(await next.sizeInBytes(), 80);
      await rig.fetch(_c, next);

      expect(await next.sizeInBytes(), 80);
      expect(rig.files.bytes, 80);
      expect(await next.getFileFromCache(_c), isNotNull);
    });

    test('pictures stored with putFile, dropped like any other', () async {
      final rig = _Rig();
      await rig.fetch(_a);
      await rig.put('styled-1', 40);
      expect(await rig.cache.sizeInBytes(), 80);

      await rig.put('styled-2', 40);

      expect(await rig.cache.sizeInBytes(), 80);
      expect(rig.files.bytes, 80);
      expect(await rig.holds(_a), isFalse);
      expect(await rig.holds('styled-2'), isTrue);
    });
  });
}

void _clearTests() {
  group('Clear', () {
    test('empties the cache, files included; covers load again', () async {
      final rig = _Rig(limit: 1000);
      await rig.fetch(_a);
      await rig.fetch(_b);
      await rig.put('styled-1', 25);

      await rig.cache.clear();

      expect(await rig.cache.sizeInBytes(), 0);
      expect(rig.files.bytes, 0);
      expect(await rig.holds(_a), isFalse);
      expect(await rig.holds('styled-1'), isFalse);
      await rig.fetch(_a);
      expect(rig.server.urls, [_a, _b, _a]);
      expect(await rig.cache.sizeInBytes(), 40);
    });

    test("the app's reset deletes the cached files too", () async {
      final rig = _Rig(limit: 1000);
      await rig.fetch(_a);
      await rig.fetch(_b);

      final api = testApiClient(
        'http://s',
        MockClient((_) async => http.Response('', 404)),
      );
      await CoverArtCacheManager(api: api, cache: rig.cache).resetLocalState();

      expect(rig.files.bytes, 0);
      expect(await rig.cache.sizeInBytes(), 0);
    });
  });
}

void _configTests() {
  group('the app cache', () {
    test('is limited to about 150 MB, with the file count out of reach', () {
      final cache = CoverDiskCache(
        repo: MemoryCoverIndex(),
        fileSystem: MemoryCoverFiles(),
        fileService: FakeCoverServer(),
      );

      expect(cache.limitBytes, 150000000);
      expect(cache.config.maxNrOfCacheObjects, greaterThanOrEqualTo(10000));
    });

    test('is kept under the package default key', () {
      expect(_Rig().cache.config.cacheKey, DefaultCacheManager.key);
    });
  });
}

void _keyTests() {
  test('a drawn picture has a key for each of its sizes, which a plain one '
      'has not', () {
    final keys = {
      for (final style in CoverStyle.values)
        for (final size in [
          (width: 512, columns: 62),
          (width: 640, columns: 62),
          (width: 512, columns: 47),
        ])
          coverCacheKey(_a, style: style, size: size),
    };

    expect(keys, hasLength(3 * (CoverStyle.values.length - 1) + 1));
    expect(keys, contains(_a));
    // Prints of an earlier run are found under it.
    expect(
      coverCacheKey(
        _a,
        style: CoverStyle.asciiFullColor,
        size: (width: 512, columns: 62),
      ),
      '$_a#asciiFullColor@512/62',
    );
  });

  test('pictures have one key per URL and style; a plain one is its URL', () {
    final keys = [
      for (final url in [_a, '$_a?size=128', '$_a?size=512', _b])
        for (final style in CoverStyle.values) coverCacheKey(url, style: style),
    ];

    expect(keys.toSet(), hasLength(keys.length));
    expect(coverCacheKey(_a), _a);
    expect(coverCacheKey(_a, style: CoverStyle.plain), _a);
  });
}
