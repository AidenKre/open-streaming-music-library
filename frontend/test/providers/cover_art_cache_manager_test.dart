import 'dart:async';
import 'dart:io' as io;
import 'dart:io' show SocketException;
import 'dart:ui' show Codec;

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

class MockCacheManager extends Mock implements BaseCacheManager {}

class FakeFileInfo extends Fake implements FileInfo {
  FakeFileInfo(this._path) {
    final fs = MemoryFileSystem();
    _file = fs.file(_path)..createSync(recursive: true);
  }
  final String _path;
  late final File _file;

  @override
  File get file => _file;
}

/// Asks [_provider] how large it decodes a file; only an image provider may
/// begin the load of another.
class _DecodeProbe extends Fake implements ImageProvider<Object> {
  _DecodeProbe(this._provider);

  final ImageProvider _provider;

  /// The width and height for a picture that is [full] pixels wide and high.
  Future<(int?, int?)> decodedSize((int, int) full) async {
    final asked = Completer<(int?, int?)>();
    final key = await _provider.obtainKey(ImageConfiguration.empty);
    _provider.loadImage(key, (buffer, {getTargetSize}) {
      buffer.dispose();
      final size = getTargetSize!(full.$1, full.$2);
      asked.complete((size.width, size.height));
      // The picture itself is not needed.
      return Completer<Codec>().future;
    });
    return asked.future;
  }
}

// New for each test.
late MockCacheManager mockCache;
late CoverArtCacheManager manager;

void main() {
  setUp(() {
    mockCache = MockCacheManager();
    manager = CoverArtCacheManager(
      api: testApiClient(
        'http://localhost:8000',
        MockClient((_) async => http.Response('', 500)),
      ),
      cache: mockCache,
    );
  });

  _resolveTests();
  _imageProviderTests();
  _clearTests();
  _noCacheTests();
  _localStoreTests();
}

void _resolveTests() {
  group('resolveArtUri', () {
    test('returns null when hasAlbumArt is false', () async {
      final uri = await manager.resolveArtUri(
        hasAlbumArt: false,
        coverArtId: 5,
      );
      expect(uri, isNull);
      verifyNever(() => mockCache.getFileFromCache(any()));
    });

    test('returns null when coverArtId is null', () async {
      final uri = await manager.resolveArtUri(
        hasAlbumArt: true,
        coverArtId: null,
      );
      expect(uri, isNull);
      verifyNever(() => mockCache.getFileFromCache(any()));
    });

    test('returns file URI when image is cached', () async {
      when(
        () => mockCache.getFileFromCache(any()),
      ).thenAnswer((_) async => FakeFileInfo('/tmp/cached_cover.jpg'));

      final uri = await manager.resolveArtUri(
        hasAlbumArt: true,
        coverArtId: 42,
      );

      expect(uri, Uri.file('/tmp/cached_cover.jpg'));
      verify(
        () => mockCache.getFileFromCache('http://localhost:8000/cover_art/42'),
      ).called(1);
    });

    // Never a network URL; uncached art is fetched into the cache and handed
    // over as file://, or null on failure.
    test(
      'fetches uncached art into the cache and returns its file URI',
      () async {
        when(
          () => mockCache.getFileFromCache(any()),
        ).thenAnswer((_) async => null);
        when(
          () => mockCache.getSingleFile(any(), headers: any(named: 'headers')),
        ).thenAnswer((_) async => FakeFileInfo('/tmp/fetched.jpg').file);

        final uri = await manager.resolveArtUri(
          hasAlbumArt: true,
          coverArtId: 42,
        );

        expect(uri, Uri.file('/tmp/fetched.jpg'));
      },
    );

    test('returns null when uncached art cannot be fetched', () async {
      when(
        () => mockCache.getFileFromCache(any()),
      ).thenAnswer((_) async => null);
      when(
        () => mockCache.getSingleFile(any(), headers: any(named: 'headers')),
      ).thenAnswer((_) => Future.error(const SocketException('offline')));

      final uri = await manager.resolveArtUri(
        hasAlbumArt: true,
        coverArtId: 42,
      );

      expect(uri, isNull);
    });
  });
}

void _imageProviderTests() {
  group('imageProvider', () {
    test('returns CoverArtImageProvider with correct URL', () {
      final provider = manager.imageProvider(42);

      expect(provider, isA<CoverArtImageProvider>());
      expect(
        (provider as CoverArtImageProvider).url,
        'http://localhost:8000/cover_art/42',
      );
    });

    test(
      'wraps provider in ResizeImage when decode dimensions are supplied',
      () {
        final provider = manager.imageProvider(
          42,
          cacheWidth: 96,
          cacheHeight: 96,
        );

        expect(provider, isA<ResizeImage>());
        final resizedProvider = provider as ResizeImage;
        expect(resizedProvider.width, 96);
        expect(resizedProvider.height, 96);
        expect(resizedProvider.imageProvider, isA<CoverArtImageProvider>());
        expect(
          (resizedProvider.imageProvider as CoverArtImageProvider).url,
          'http://localhost:8000/cover_art/42',
        );
      },
    );

    test('decodes a picture in its own proportions, just large enough to cover '
        'the box, never enlarged and at most 2048 pixels long', () async {
      when(
        () => mockCache.getSingleFile(any(), headers: any(named: 'headers')),
      ).thenAnswer((_) async => FakeFileInfo('/tmp/cover.jpg').file);

      for (final (:picture, :width, :height, :decoded) in const [
        (picture: (512, 256), width: 64, height: 64, decoded: (128, 64)),
        (picture: (256, 512), width: 64, height: 64, decoded: (64, 128)),
        (picture: (500, 500), width: 100, height: 50, decoded: (100, 100)),
        (picture: (512, 256), width: 64, height: null, decoded: (64, 32)),
        (picture: (512, 256), width: null, height: 64, decoded: (128, 64)),
        (picture: (90, 30), width: 64, height: 64, decoded: (90, 30)),
        (
          picture: (6000, 3000),
          width: 2048,
          height: 2048,
          decoded: (2048, 1024),
        ),
        (picture: (9000, 1), width: 64, height: 64, decoded: (2048, 1)),
      ]) {
        expect(
          await _DecodeProbe(
            manager.imageProvider(42, cacheWidth: width, cacheHeight: height),
          ).decodedSize(picture),
          decoded,
          reason: '$picture in $width x $height',
        );
      }
    });
  });
}

void _clearTests() {
  group('clear', () {
    test('empties the backing cache', () async {
      when(() => mockCache.emptyCache()).thenAnswer((_) async {});

      await manager.clear();

      verify(() => mockCache.emptyCache()).called(1);
    });

    test('noop cache can be cleared', () async {
      await CoverArtCacheManager.noop().clear();
    });
  });
}

void _noCacheTests() {
  group('noop constructor', () {
    test('imageProvider returns NetworkImage', () {
      final noop = CoverArtCacheManager.noop();
      final provider = noop.imageProvider(42);
      expect(provider, isA<NetworkImage>());
    });

    test(
      'resolveArtUri returns null without a cache (never a network URL)',
      () async {
        final noop = CoverArtCacheManager.noop(
          api: testApiClient(
            'http://localhost:8000',
            MockClient((_) async => http.Response('', 500)),
          ),
        );
        final uri = await noop.resolveArtUri(hasAlbumArt: true, coverArtId: 42);
        expect(uri, isNull);
      },
    );
  });
}

void _localStoreTests() {
  // Art downloaded to this device is served from its file, with no cache
  // lookup and no network fetch.
  group('with a local store', () {
    late io.Directory dir;
    late LocalCoverArtStore store;
    late CoverArtCacheManager withStore;

    setUp(() {
      dir = io.Directory.systemTemp.createTempSync('cover_art_local_');
      final api = testApiClient(
        'http://localhost:8000',
        MockClient((_) async => http.Response('', 500)),
      );
      store = LocalCoverArtStore(dir, api);
      store.fileFor(7).writeAsBytesSync([1, 2, 3]);
      withStore = CoverArtCacheManager(
        api: api,
        cache: mockCache,
        localStore: store,
      );
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('imageProvider reads a stored cover from its file', () {
      final provider = withStore.imageProvider(7);
      expect(provider, isA<FileImage>());
      expect((provider as FileImage).file.path, store.fileFor(7).path);
      verifyZeroInteractions(mockCache);
    });

    test('imageProvider goes through the cache for a cover not stored', () {
      final provider = withStore.imageProvider(8);
      expect(provider, isA<CoverArtImageProvider>());
      expect(
        (provider as CoverArtImageProvider).url,
        'http://localhost:8000/cover_art/8',
      );
    });

    test('localArtUri is the stored file, null when not stored', () {
      expect(withStore.localArtUri(7), Uri.file(store.fileFor(7).path));
      expect(withStore.localArtUri(8), isNull);
    });

    test(
      'resolveArtUri answers with the stored file before the cache',
      () async {
        final uri = await withStore.resolveArtUri(
          hasAlbumArt: true,
          coverArtId: 7,
        );
        expect(uri, Uri.file(store.fileFor(7).path));
        verifyZeroInteractions(mockCache);
      },
    );

    test('clear empties the local store as well as the cache', () async {
      when(() => mockCache.emptyCache()).thenAnswer((_) async {});
      await withStore.clear();
      verify(() => mockCache.emptyCache()).called(1);
      expect(store.has(7), isFalse);
    });
  });
}
