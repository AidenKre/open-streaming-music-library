import 'dart:io' show SocketException;
import 'dart:io' as io;

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:frontend/api/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';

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

void main() {
  late MockCacheManager mockCache;
  late CoverArtCacheManager manager;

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
  });

  group('prefetch', () {
    test('fetches each distinct cover art ID through the cache', () {
      when(
        () => mockCache.getSingleFile(any()),
      ).thenAnswer((_) async => FakeFileInfo('/tmp/cover.jpg').file);

      manager.prefetch([1, 2, 3, 2]);

      verify(
        () => mockCache.getSingleFile('http://localhost:8000/cover_art/1'),
      ).called(1);
      verify(
        () => mockCache.getSingleFile('http://localhost:8000/cover_art/2'),
      ).called(1);
      verify(
        () => mockCache.getSingleFile('http://localhost:8000/cover_art/3'),
      ).called(1);
      // downloadFile bypasses the cache and always hits the network.
      verifyNever(() => mockCache.downloadFile(any()));
    });

    test('a failed fetch (e.g. offline) is swallowed, not unhandled', () async {
      when(
        () => mockCache.getSingleFile(any()),
      ).thenAnswer((_) => Future.error(const SocketException('offline')));

      manager.prefetch([1]);
      // Let the failed future complete; an unhandled error would fail the
      // test.
      await Future<void>.delayed(Duration.zero);
      verify(() => mockCache.getSingleFile(any())).called(1);
    });

    test('does nothing for empty list', () {
      manager.prefetch([]);
      verifyNever(() => mockCache.getSingleFile(any()));
    });
  });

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

    test('prefetch is a no-op', () {
      final noop = CoverArtCacheManager.noop();
      // Should not throw
      noop.prefetch([1, 2, 3]);
    });
  });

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

    test('prefetch skips stored covers and fetches the others', () {
      when(
        () => mockCache.getSingleFile(any()),
      ).thenAnswer((_) async => FakeFileInfo('/tmp/cover.jpg').file);

      withStore.prefetch([7, 8]);

      verify(
        () => mockCache.getSingleFile('http://localhost:8000/cover_art/8'),
      ).called(1);
      verifyNever(
        () => mockCache.getSingleFile('http://localhost:8000/cover_art/7'),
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
