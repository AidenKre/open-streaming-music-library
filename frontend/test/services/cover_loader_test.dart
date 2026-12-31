// The cover loader: which picture is asked for and under which key, what the
// tiles draw, and what the system's media controls are handed.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file/file.dart' as fs;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/now_playing_publisher.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/widgets/cover_art_image.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/memory_cover_cache.dart';
import '../helpers/test_container.dart';

const _url = 'http://s/cover_art/7';

ApiClient _api() =>
    testApiClient('http://s', MockClient((_) async => http.Response('', 404)));

Future<void> _load(ImageProvider provider) async {
  await (provider as CoverArtImageProvider).load();
  await pumpEventQueue();
}

/// Loads one thumbnail [loads] times from a server that at first has no room to
/// keep it and sends the full picture, of 90 bytes, in place of its 10. The
/// headers are the ones the server's own tests hold it to. It answers the
/// requests that are [failing], counted from 1, with an error.
Future<({List<int> lengths, int requests})> _loadsFromAFullServer(
  int loads, {
  Set<int> failing = const {},
  Map<String, String>? authHeaders,
}) async {
  final file = File('../backend/tests/contracts/cover_art_cache_control.json');
  final headers = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  var requests = 0;
  final client = MockClient((_) async {
    final full = ++requests == 1;
    if (failing.contains(requests)) return http.Response('', 503);
    return http.Response.bytes(
      Uint8List(full ? 90 : 10),
      200,
      headers: {
        'content-type': 'image/jpeg',
        'cache-control':
            headers[full ? 'full_picture_in_its_place' : 'thumbnail'] as String,
      },
    );
  });
  final cache = CoverDiskCache(
    repo: MemoryCoverIndex(),
    fileSystem: MemoryCoverFiles(),
    fileService: HttpFileService(httpClient: client),
  );
  final picture =
      CoverArtCacheManager(
            api: _api(),
            cache: cache,
            authHeaders: authHeaders,
            mayAttachToken: () async => true,
          ).imageProvider(7, size: CoverSize.small)
          as CoverArtImageProvider;
  final lengths = <int>[];
  for (var i = 0; i < loads; i++) {
    lengths.add(await (await picture.load()).length());
    await pumpEventQueue();
  }
  return (lengths: lengths, requests: requests);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    imageCache
      ..clear()
      ..clearLiveImages();
  });

  _thumbnailTests();
  _failedReloadTests();
  _existingUserTests();
  _tileSizeTests();
  _tileLoadTests();
  _artworkTests();
  _drawnCoverTests();
}

void _thumbnailTests() {
  group('the loader', () {
    test('keeps one cache entry per thumbnail size', () async {
      final disk = MemoryCoverCache();
      final manager = CoverArtCacheManager(api: _api(), cache: disk.cache);

      for (final size in CoverSize.values) {
        final provider = manager.imageProvider(7, size: size);
        final url = '$_url?size=${size.pixels}';
        expect((provider as CoverArtImageProvider).url, url);
        await _load(provider);
        await _load(provider);
      }

      expect(disk.server.urls, ['$_url?size=128', '$_url?size=512']);
      for (final size in CoverSize.values) {
        final key = '$_url?size=${size.pixels}';
        expect(await disk.cache.getFileFromCache(key), isNotNull);
      }
      expect(await disk.cache.getFileFromCache(_url), isNull);

      // A full picture in place of the thumbnail is not its entry.
      final loads = await _loadsFromAFullServer(3);
      expect(loads.lengths, [90, 10, 10]);
      expect(loads.requests, 2);
    });

    test('sends the token for a thumbnail only when permitted', () async {
      final disk = MemoryCoverCache();
      var permit = true;
      final manager = CoverArtCacheManager(
        api: _api(),
        cache: disk.cache,
        authHeaders: const {'Authorization': 'Bearer t'},
        mayAttachToken: () async => permit,
      );
      await _load(manager.imageProvider(7, size: CoverSize.small));
      expect(disk.server.requests.single.headers, {
        'Authorization': 'Bearer t',
      });

      permit = false;
      // Served from disk: nothing is asked of the server.
      await _load(manager.imageProvider(7, size: CoverSize.small));
      await expectLater(
        _load(manager.imageProvider(8, size: CoverSize.small)),
        throwsStateError,
      );
      expect(disk.server.requests, hasLength(1));
    });

    test('draws a downloaded cover from the device at any size', () async {
      final dir = await Directory.systemTemp.createTemp('cover_loader_');
      addTearDown(() => dir.delete(recursive: true));
      final store = LocalCoverArtStore(dir, _api());
      await store.fileFor(7).writeAsBytes([1, 2, 3]);
      final manager = CoverArtCacheManager(api: _api(), localStore: store);

      final local = manager.imageProvider(7, size: CoverSize.small);
      final remote = manager.imageProvider(8, size: CoverSize.large);

      expect((local as FileImage).file.path, store.fileFor(7).path);
      expect((remote as NetworkImage).url, 'http://s/cover_art/8?size=512');
      expect(manager.localArtUri(7), Uri.file(store.fileFor(7).path));
    });
  });
}

void _failedReloadTests() {
  for (final (user, authHeaders) in [
    ('without a token', null),
    ('with one', {'Authorization': 'Bearer t'}),
  ]) {
    test('$user a picture that has to be loaded again is the one on the device '
        'while that fails, and the new one as soon as it does not', () async {
      final loads = await _loadsFromAFullServer(
        4,
        failing: {2, 3},
        authHeaders: authHeaders,
      );
      expect(loads.lengths, [90, 90, 90, 10]);
      expect(loads.requests, 4);

      // With nothing on the device the load fails.
      await expectLater(
        _loadsFromAFullServer(1, failing: {1}, authHeaders: authHeaders),
        throwsA(isA<HttpExceptionWithStatus>()),
      );
    });
  }
}

void _existingUserTests() {
  test('playback lookup and tiles without a size keep the cover URL as '
      'their key', () async {
    final disk = MemoryCoverCache();
    final manager = CoverArtCacheManager(api: _api(), cache: disk.cache);

    final uri = await manager.resolveArtUri(hasAlbumArt: true, coverArtId: 7);
    final tile = manager.imageProvider(7) as CoverArtImageProvider;
    await _load(tile);

    expect(disk.server.urls, [_url]);
    expect(tile.url, _url);
    final cached = await disk.cache.getFileFromCache(_url);
    expect(uri, Uri.file(cached!.file.path));
  });
}

void _drawnCoverTests() {
  const size = (width: 512, columns: 62);

  test('a drawn cover is kept in the disk cache: it counts towards its size, '
      'is read back, and Clear removes it', () async {
    final disk = MemoryCoverCache(lengthOf: (_) => 40);
    final manager = CoverArtCacheManager(api: _api(), cache: disk.cache);
    await _load(manager.imageProvider(7));
    final key = manager.drawnCoverKey(7, style: .asciiFullColor, size: size);
    expect(key, coverCacheKey(_url, style: .asciiFullColor, size: size));
    expect(await manager.drawnCover(key), isNull);

    await manager.storeDrawnCover(
      key,
      Uint8List.fromList([1, 2, 3]),
      clearsBefore: manager.clears,
    );

    expect(await manager.drawnCover(key), [1, 2, 3]);
    expect(await disk.cache.sizeInBytes(), 43);
    // The system's media controls get the original all the same.
    final uri = await manager.resolveArtUri(hasAlbumArt: true, coverArtId: 7);
    expect(
      disk.files.disk.file(uri!.toFilePath()).readAsBytesSync(),
      hasLength(40),
    );

    await manager.clear();
    expect(await manager.drawnCover(key), isNull);
    expect(disk.files.bytes, 0);
    expect(disk.server.urls, [_url]);
  });

  test('a cover whose drawing began before Clear is not kept, also when it is '
      'asked for again meanwhile; one that is drawn after it is', () async {
    final disk = MemoryCoverCache();
    final manager = CoverArtCacheManager(api: _api(), cache: disk.cache);
    final key = manager.drawnCoverKey(7, style: .asciiFullColor, size: size);

    // The reset clears through the manager; the cache can be cleared alone.
    for (final clear in [manager.clear, disk.cache.clear]) {
      final before = manager.clears;
      expect(await manager.drawnCover(key), isNull);
      await clear();
      final after = manager.clears;
      expect(await manager.drawnCover(key), isNull);
      await manager.storeDrawnCover(key, Uint8List(3), clearsBefore: before);

      expect(await disk.cache.sizeInBytes(), 0);
      expect(await manager.drawnCover(key), isNull);
      await manager.storeDrawnCover(key, Uint8List(5), clearsBefore: after);
      expect(await manager.drawnCover(key), hasLength(5));
      await clear();
    }
  });

  test('without a disk cache a drawn cover is not kept', () async {
    final manager = CoverArtCacheManager.noop(api: _api());
    final key = manager.drawnCoverKey(7, style: .asciiFullColor, size: size);

    await manager.storeDrawnCover(
      key,
      Uint8List(3),
      clearsBefore: manager.clears,
    );

    expect(await manager.drawnCover(key), isNull);
  });
}

Widget _app(CoverArtCacheManager manager, Widget child) => ProviderScope(
  overrides: [coverArtCacheProvider.overrideWithValue(manager)],
  child: MaterialApp(home: Scaffold(body: child)),
);

Widget _tile(int? id, {bool hasArt = true, double? width, double? height}) =>
    CoverArtImage(
      hasAlbumArt: hasArt,
      coverArtId: id,
      width: width,
      height: height,
      borderRadius: BorderRadius.zero,
      fallback: const Icon(Icons.music_note),
    );

void _tileSizeTests() {
  // Drawn width, pixel ratio, thumbnail.
  const cases = [
    (64.0, 2.0, 128),
    (65.0, 2.0, 512),
    (128.0, 1.0, 128),
    (129.0, 1.0, 512),
    (40.0, 3.0, 128),
    (60.0, 3.0, 512),
  ];
  for (final (width, ratio, pixels) in cases) {
    testWidgets('a tile $width wide at ratio $ratio loads the $pixels px '
        'thumbnail', (tester) async {
      tester.view.devicePixelRatio = ratio;
      addTearDown(tester.view.resetDevicePixelRatio);
      final manager = CoverArtCacheManager.noop(api: _api());

      await tester.pumpWidget(
        _app(
          manager,
          Center(
            child: _tile(7, width: width, height: width),
          ),
        ),
      );

      final image = tester.widget<Image>(find.byType(Image)).image;
      final network = (image as ResizeImage).imageProvider as NetworkImage;
      expect(network.url, '$_url?size=$pixels');
    });
  }

  testWidgets('a tile without a width picks by the room it is given', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    final manager = CoverArtCacheManager.noop(api: _api());

    for (final (room, pixels) in [(100.0, 128), (300.0, 512)]) {
      await tester.pumpWidget(
        _app(
          manager,
          Center(
            child: SizedBox(width: room, height: room, child: _tile(7)),
          ),
        ),
      );

      final image = tester.widget<Image>(find.byType(Image)).image;
      final network = (image as ResizeImage).imageProvider as NetworkImage;
      expect(network.url, '$_url?size=$pixels');
    }
  });
}

/// Records what the tiles ask for; no fetch ever finishes.
class _SpyDisk extends Fake implements BaseCacheManager {
  final urls = <String>[];

  @override
  Future<fs.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) {
    urls.add(url);
    return Completer<fs.File>().future;
  }
}

void _tileLoadTests() {
  testWidgets('an album with no art keeps the plain placeholder and asks for '
      'nothing', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    final spy = _SpyDisk();

    await tester.pumpWidget(
      _app(
        CoverArtCacheManager(api: _api(), cache: spy),
        Column(
          children: [
            _tile(5, hasArt: false, width: 48, height: 48),
            _tile(null, width: 48, height: 48),
            _tile(6, width: 48, height: 48),
          ],
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(Icons.music_note), findsNWidgets(3));
    expect(find.byType(Image), findsOneWidget);
    expect(spy.urls, ['http://s/cover_art/6?size=128']);
  });

  testWidgets('a scroll view of covers loads what is visible and one screen '
      'ahead', (tester) async {
    tester.view
      ..devicePixelRatio = 1.0
      ..physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    final spy = _SpyDisk();

    await tester.pumpWidget(
      _app(
        CoverArtCacheManager(api: _api(), cache: spy),
        ListView.builder(
          scrollCacheExtent: coverScrollCacheExtent,
          itemExtent: 100,
          itemCount: 100,
          itemBuilder: (_, i) => _tile(i + 1, width: 64, height: 100),
        ),
      ),
    );
    await tester.pump();

    // Six rows fill the screen; six more are the screen ahead.
    expect(spy.urls.length, inInclusiveRange(12, 13));
    expect(spy.urls.first, 'http://s/cover_art/1?size=128');
    expect(spy.urls, contains('http://s/cover_art/12?size=128'));
    expect(spy.urls, everyElement(endsWith('?size=128')));
  });
}

const _playing = AudioState(
  playback: PlaybackSlice(
    currentTrack: TrackUI(
      uuidId: 'u1',
      createdAt: 0,
      lastUpdated: 0,
      revision: 1,
      title: 't',
      artist: 'a',
      duration: 120,
      bitrateKbps: 320,
      sampleRateHz: 44100,
      channels: 2,
      hasAlbumArt: true,
      coverArtId: 7,
    ),
    status: PlayerStatus.playing,
    playWhenReady: true,
  ),
  queue: QueueSlice(sessionId: 1, currentItemId: 1),
);

void _artworkTests() {
  group('the system media controls', () {
    for (final style in CoverStyle.values) {
      test('get the original picture with the ${style.name} cover style, '
          'thumbnails already cached', () async {
        SharedPreferences.setMockInitialValues({
          'settings.coverStyle': style.name,
        });
        // The original is 90 bytes, the thumbnails 10 and 30.
        final disk = MemoryCoverCache(
          lengthOf: (url) => url.endsWith('=128')
              ? 10
              : url.endsWith('=512')
              ? 30
              : 90,
        );
        final dir = await Directory.systemTemp.createTemp('cover_art_none_');
        addTearDown(() => dir.delete(recursive: true));
        final container = testContainer(
          api: _api(),
          overrides: [
            coverArtDiskCacheProvider.overrideWithValue(disk.cache),
            coverArtDirectoryProvider.overrideWithValue(dir),
          ],
        );
        container.listen(settingsProvider, (_, _) {});
        final settings = await container.read(settingsProvider.future);
        expect(settings.get(Setting.coverStyle), style);
        final manager = container.read(coverArtCacheProvider);
        for (final size in CoverSize.values) {
          await _load(manager.imageProvider(7, size: size));
        }
        await disk.cache.putFile(
          _url,
          Uint8List(20),
          key: coverCacheKey('$_url?size=512', style: style),
        );
        await pumpEventQueue();

        final bridge = AudioServiceBridge();
        NowPlayingPublisher(bridge, manager).onState(null, _playing);
        await pumpEventQueue();

        final art = bridge.mediaItem.value!.artUri!;
        expect(art.scheme, 'file');
        expect(
          disk.files.disk.file(art.toFilePath()).readAsBytesSync(),
          hasLength(90),
        );
        expect(disk.server.urls.last, _url);
      });
    }
  });
}
