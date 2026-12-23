import 'dart:async';
import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/no_redirect_client.dart';
import 'package:frontend/api/scope_token_route.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;

import '../helpers/lib_sources.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

/// The transport under the wrapper: records each request and answers it with
/// a redirect to another host, or with what that host would send when the
/// request lets the redirect be followed.
class _Redirecting extends http.BaseClient {
  int status = 302;
  bool closed = false;
  final seen = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    seen.add(request);
    await request.finalize().drain<void>();
    if (request.followRedirects) {
      return http.StreamedResponse(Stream.value([1, 2, 3]), 200);
    }
    return http.StreamedResponse(
      const Stream.empty(),
      status,
      headers: {'location': 'http://elsewhere/'},
    );
  }

  @override
  void close() => closed = true;
}

void main() {
  late _Redirecting wire;
  late AuthenticatedClient signedIn;
  late ApiClient api;

  setUp(() {
    wire = _Redirecting();
    signedIn = AuthenticatedClient(
      NoRedirectClient(wire),
      testCredentials,
      permit: const FixedPermit(),
    );
    api = ApiClient('http://s', signedIn);
  });

  void expectOneUnfollowed() {
    expect(wire.seen, hasLength(1));
    expect(wire.seen.single.followRedirects, isFalse);
    expect(wire.seen.single.url.host, 's');
  }

  Directory temporaryDirectory() {
    final dir = Directory.systemTemp.createTempSync('osml-no-redirect-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }

  Matcher refusedWith(int status) => throwsA(
    isA<ApiException>().having((e) => e.statusCode, 'statusCode', status),
  );

  group('a redirect is not followed', () {
    for (final status in [301, 302, 303, 307, 308]) {
      test('an API call fails on a $status', () async {
        wire.status = status;
        await expectLater(api.getJson(['tracks']), refusedWith(status));
        expectOneUnfollowed();
      });
    }

    test('an API call with a body fails', () async {
      await expectLater(api.postJson(['jobs'], body: {}), refusedWith(302));
      expectOneUnfollowed();
    });

    test('a streamed upload fails', () async {
      wire.status = 307;
      await expectLater(
        api.putStream(['upload'], body: Stream.value([1, 2, 3]), length: 3),
        refusedWith(307),
      );
      expectOneUnfollowed();
    });

    test('a cover image for the disk cache gets the redirect back', () async {
      final route = ScopeTokenRoute()..attach(signedIn);
      final response = await HttpFileService(
        httpClient: route.client,
      ).get(api.coverArtUrl(7));
      expect(response.statusCode, 302);
      expectOneUnfollowed();
    });

    test('a cover image saved with a download is not stored', () async {
      final store = LocalCoverArtStore(temporaryDirectory(), api);
      expect(await store.download(7), isFalse);
      expect(store.has(7), isFalse);
      expectOneUnfollowed();
    });

    test('a track download fails', () async {
      final db = testDatabase();
      final dir = temporaryDirectory();
      final downloader = TrackDownloader(
        db: db,
        coverArtStore: LocalCoverArtStore(dir, api),
        directoryProvider: () async => dir,
        apiClient: api,
      );
      final outcome = await downloader.download(
        job: const DownloadJob(
          uuidId: 'u1',
          title: 't',
          artist: 'a',
          quality: '320',
          status: Queued(),
        ),
        generationCheck: () => true,
        onProgress: (_) {},
        registerCanceller: (_) {},
        unregisterCanceller: () {},
      );
      expect(outcome.kind, DownloadOutcomeKind.otherFailure);
      expect(outcome.errorMessage, 'HTTP 302');
      expectOneUnfollowed();
    });
  });

  test('closing the wrapper closes the transport', () {
    NoRedirectClient(wire).close();
    expect(wire.closed, isTrue);
  });

  group('where the app makes its transport', () {
    test('the provider default follows no redirect', () {
      expect(testContainer().read(httpClientProvider), isA<NoRedirectClient>());
    });

    test('every raw client in lib is wrapped', () {
      final code = libSources().values.map(sourceWithoutLineComments).join();
      final raw = RegExp(r'\bhttp\.Client\(\)').allMatches(code).length;
      final wrapped = RegExp(
        r'NoRedirectClient\(http\.Client\(\)\)',
      ).allMatches(code).length;
      expect(raw, 2);
      expect(wrapped, raw);
    });
  });
}
