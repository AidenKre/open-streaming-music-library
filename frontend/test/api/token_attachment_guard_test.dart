// Guard: the session token reaches a server
// only through the one place, `AuthenticatedClient` (which asks the binding
// gate per request), plus the reviewed exceptions listed below.
//
// 1. Static: every way to put a token on a request (`bearerAuthHeader(`, an
//    `Authorization` header literal, `HttpHeaders.authorizationHeader`, a
//    `Bearer ` literal, `access_token`, a media-token read, the session token
//    itself, a new token client or a raw HTTP client) is counted per file in
//    `lib/`, comments excluded. Any new occurrence, in a new file or
//    an allowed one, fails until the allow-list below is updated on purpose,
//    with a reason and a review of the gate check on that path.
// 2. Behavioural: a real signed-in scope (real token client, real gate) whose
//    server is not verified drives every token-carrying sender the app has;
//    no request that reaches the transport or the cover-art cache carries
//    the token.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as file;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/api/auth_api.dart';
import 'package:frontend/api/lastfm_api.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/source_failure_classifier.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/queue_warm_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../architecture/layering_rules.dart' show appSources;
import '../architecture/source_tree.dart';
import '../helpers/cover_load.dart';
import '../helpers/lib_sources.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

/// Pattern name -> regular expression (applied per line, comments removed).
final _patterns = <String, RegExp>{
  'bearerAuthHeader(': RegExp(r'bearerAuthHeader\('),
  'Authorization literal': RegExp(
    r'''['"]authorization['"]''',
    caseSensitive: false,
  ),
  'authorizationHeader': RegExp(r'authorizationHeader'),
  'Bearer literal': RegExp(r'''['"]Bearer '''),
  'access_token': RegExp(r'access_token'),
  'mediaToken read': RegExp(r'\.mediaToken\b'),
  'new AuthenticatedClient': RegExp(r'\bAuthenticatedClient\('),
  'revoke exemption': RegExp(r'\b(revokeExemption|revokeOnceClient)\('),
  'raw HTTP client': RegExp(
    r'(\bhttp\.Client\(\)|\bHttpClient\(|\bIOClient\()',
  ),
  // A media token handed to a URL builder.
  'mediaToken: argument': RegExp(r'\bmediaToken:'),
};

/// How often the code of [file] names the session token of `Credentials`. No
/// other type has a member of this name, so whatever holds the credentials is
/// called and however the token is taken from them, it is named.
int _sessionTokens(SourceFile file) =>
    file.names.where((name) => name.split('.').last == 'sessionToken').length;

/// The reviewed places, with exact counts per pattern. Changing this map is
/// a security review: say why the new place is safe (which gate check it
/// passes). Any file or pattern not listed must not occur at all.
const _allowed = <String, Map<String, int>>{
  // The one place: formats and attaches the header after the permit, and
  // the one-shot revoke exemption.
  'lib/api/authenticated_client.dart': {
    'bearerAuthHeader(': 3,
    'Authorization literal': 5,
    'Bearer literal': 1,
    'new AuthenticatedClient': 1,
    'session token': 2,
    'revoke exemption': 1,
  },
  // Builds the scope's token client with the gate permit; the shared
  // transport.
  'lib/api/api_client_provider.dart': {
    'new AuthenticatedClient': 1,
    'raw HTTP client': 1,
  },
  // The log-out/Disconnect exemption, taken while the revoke rule holds.
  'lib/api/api_client.dart': {'revoke exemption': 2},
  'lib/services/local_reset_service.dart': {'revoke exemption': 1},
  // The held sign-in's revoke: a session the login just issued, sent once
  // through the unhooked client to the server that issued it.
  'lib/api/auth_api.dart': {'bearerAuthHeader(': 1, 'mediaToken: argument': 1},
  'lib/services/session/sign_in_flow.dart': {'session token': 1},
  // Stores and parses the sign-in.
  'lib/services/credential_store.dart': {
    'mediaToken read': 1,
    'mediaToken: argument': 1,
    'session token': 4,
  },
  // Cover art: the header goes per request only after whenMaySendTokenTo
  // (the gate's rule); the player's media token (gated later, at the
  // stream-URL build).
  'lib/playback/audio_dependencies.dart': {
    'bearerAuthHeader(': 1,
    'session token': 1,
    'mediaToken read': 1,
  },
  // Media-token URL builders and log redaction.
  'lib/playback/stream_uris.dart': {'access_token': 4},
  // The player: the one stream-URL build with the media token, after the
  // gate's permit; reads the token back for redaction.
  'lib/playback/just_audio_engine.dart': {
    'access_token': 1,
    'mediaToken: argument': 1,
  },
  // The upload preview: the media token only after whenMaySendTokenTo.
  'lib/playback/preview_player.dart': {
    'mediaToken read': 1,
    'mediaToken: argument': 3,
  },
  // The process-lifetime transport.
  'lib/main.dart': {'raw HTTP client': 1},
};

/// Counts per file and pattern over `lib/`, comments removed. Generated
/// files are skipped. Computed once, on first use.
Map<String, Map<String, int>> _scan() => _scanned ??= _scanSources();

Map<String, Map<String, int>>? _scanned;

Map<String, Map<String, int>> _scanSources() {
  final found = <String, Map<String, int>>{};
  for (final MapEntry(key: name, value: text) in libSources().entries) {
    if (name.endsWith('.g.dart')) continue;
    final path = 'lib/${name.replaceAll(r'\', '/')}';
    for (final raw in const LineSplitter().convert(text)) {
      final line = _withoutComment(raw);
      if (line.trim().isEmpty) continue;
      _patterns.forEach((name, re) {
        final n = re.allMatches(line).length;
        if (n > 0) {
          final counts = found.putIfAbsent(path, () => {});
          counts[name] = (counts[name] ?? 0) + n;
        }
      });
    }
  }
  for (final file in appSources.files.values) {
    final n = _sessionTokens(file);
    if (n > 0) {
      found.putIfAbsent('lib/${file.path}', () => {})['session token'] = n;
    }
  }
  return found;
}

/// The line without a `//` comment that is not inside a string literal.
String _withoutComment(String line) {
  String? quote;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (quote != null) {
      if (ch == r'\') {
        i++;
      } else if (ch == quote) {
        quote = null;
      }
    } else if (ch == "'" || ch == '"') {
      quote = ch;
    } else if (ch == '/' && i + 1 < line.length && line[i + 1] == '/') {
      return line.substring(0, i);
    }
  }
  return line;
}

/// One request as it left the app.
class _Seen {
  _Seen(this.method, this.url, this.headers);
  final String method;
  final Uri url;
  final Map<String, String> headers;

  bool get carriesToken =>
      headers.keys.any((k) => k.toLowerCase() == 'authorization') ||
      url.queryParameters.containsKey('access_token');

  @override
  String toString() => '$method $url $headers';
}

/// The cover-art disk cache: nothing cached, every fetch recorded.
class _SpyArtCache extends Fake implements CoverDiskCache {
  _SpyArtCache(this.seen);
  final List<_Seen> seen;

  /// The cover-art ID of each cache lookup, in order.
  final lookups = <int>[];
  final _lookupWaiters = <int, Completer<void>>{};

  /// Completes once the cache was asked for the art with [coverArtId].
  Future<void> lookedUp(int coverArtId) => lookups.contains(coverArtId)
      ? Future.value()
      : _lookupWaiters.putIfAbsent(coverArtId, Completer<void>.new).future;

  @override
  Future<file.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) {
    seen.add(_Seen('GET(cache)', Uri.parse(url), headers ?? const {}));
    return Future.error(const SocketException('spy: no network'));
  }

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    final id = int.parse(Uri.parse(key).pathSegments.last);
    lookups.add(id);
    _lookupWaiters.remove(id)?.complete();
    return null;
  }
}

/// Completes once the download job of [uuidId] is no longer running: it
/// ended, or it sits queued (offline, or withheld until the server is
/// verified).
Future<void> _downloadSettled(DownloadManager downloads, String uuidId) {
  bool settled() =>
      downloads.state.jobs.any((j) => j.uuidId == uuidId && !j.isActive);
  if (settled()) return Future.value();
  final done = Completer<void>();
  void check() {
    if (done.isCompleted || !settled()) return;
    downloads.removeListener(check);
    done.complete();
  }

  downloads.addListener(check);
  return done.future;
}

/// Warm-up has its own withheld test (its debounce timer would outlive
/// the sweep).
class _NoWarmTimer extends Fake implements QueueWarmService {
  @override
  void scheduleWarmUuids(List<String> trackUuids, {required String quality}) {}
  @override
  void dispose() {}
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  group('static: every token attachment is in a reviewed place', () {
    test('no token use outside the allow-list, and no new one inside it', () {
      final found = _scan();
      final problems = <String>[];
      found.forEach((path, counts) {
        final allowed = _allowed[path];
        counts.forEach((pattern, n) {
          final ok = allowed?[pattern];
          if (ok != n) {
            problems.add('$path: $pattern x$n (allowed: ${ok ?? 0})');
          }
        });
      });
      // A reviewed place that disappeared also needs the list updated.
      _allowed.forEach((path, counts) {
        counts.forEach((pattern, n) {
          if ((found[path]?[pattern] ?? 0) != n &&
              n > 0 &&
              !problems.any((p) => p.startsWith('$path: $pattern '))) {
            problems.add(
              '$path: $pattern x${found[path]?[pattern] ?? 0} '
              '(allowed: $n)',
            );
          }
        });
      });
      expect(
        problems,
        isEmpty,
        reason:
            'A request that carries the session or media token must '
            'go through AuthenticatedClient. If this '
            'place is reviewed and safe, add it to _allowed with a reason.',
      );
    });

    test('the session token is seen whatever holds it and however it is '
        'taken', () {
      for (final (code, uses) in [
        ('final a = signIn.sessionToken;', 1),
        ('final a = held()?.sessionToken;', 1),
        ('final a = switch (b) { Credentials(:final sessionToken) => 1 };', 1),
        ('final a = b..sessionToken..sessionToken;', 2),
        ("final a = listen.token; // signIn.sessionToken", 0),
      ]) {
        final tree = SourceTree({'a.dart': code}, package: 'frontend');
        expect(_sessionTokens(tree.files['a.dart']!), uses, reason: code);
      }
      const signedIn = Credentials(
        token: 'the-session-token',
        mediaToken: 'the-media-token',
        userId: 1,
        username: 'tester',
      );
      expect(signedIn.sessionToken, 'the-session-token');
      expect(signedIn.toJson()['token'], 'the-session-token');
      expect(
        [
          for (final file in appSources.files.values)
            for (final type in file.types)
              if (type.fields.contains('sessionToken')) type.name,
        ],
        ['Credentials'],
      );
    });

    // The process-wide cover-art disk cache
    // queues its downloads, so its HTTP must reach the live scope's token
    // client at the send (scope token route), not carry a header decided
    // earlier.
    test('the cover-art disk cache sends through the scope token route', () {
      final main = libSources()['main.dart']!;
      expect(main, isNot(contains('DefaultCacheManager()')));
      expect(
        main,
        contains('HttpFileService(httpClient: scopeTokenRoute.client)'),
      );
    });

    // The player puts the media token in a stream
    // URL only through the gate's permit, and the scope wires the permit and
    // the gate's verdicts into the engine.
    test('the player attaches the media token only through the permit', () {
      final engine = libSources()['playback/just_audio_engine.dart']!;
      expect(
        engine,
        contains(
          'final token = allowToken ? _permittedMediaToken(bare) : null;',
        ),
      );
      expect(
        engine,
        matches(RegExp(r'quality: quality,\s*mediaToken: token,\s*\);')),
      );
      final wiring = libSources()['playback/audio_dependencies.dart']!;
      expect(wiring, contains('mediaTokenPermit: gate,'));
      expect(wiring, contains('ref.read(streamsUnavailableProvider)'));
      // The gate's verdicts reach the engine through the queue player's lane.
      final core = libSources()['playback/queue_player.dart']!;
      expect(core, contains('mediaTokenActionFor('));
    });

    test('the scan sees the one place (it is not vacuous)', () {
      final found = _scan();
      expect(
        found['lib/api/authenticated_client.dart']?['bearerAuthHeader('],
        3,
      );
      expect(found.keys, contains('lib/api/api_client_provider.dart'));
    });
  });

  group('behavioural: nothing carries the token to an unverified server', () {
    late AppDatabase db;
    late Directory dir;
    late List<_Seen> seen;
    late _SpyArtCache artCache;
    late Future<http.Response> Function(http.Request) server;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'serverUrl': 'http://s'});
      final originalPoll = ConversionJobsNotifier.pollInterval;
      addTearDown(() => ConversionJobsNotifier.pollInterval = originalPoll);
      ConversionJobsNotifier.pollInterval = const Duration(days: 1);
      db = testDatabase(closeAtEnd: false);
      dir = await Directory.systemTemp.createTemp('osml-token-guard-');
      seen = [];
      artCache = _SpyArtCache(seen);
      await seedTestBinding(db, baseUrl: 'http://s', instanceId: 'inst-A');
      await db
          .into(db.tracks)
          .insert(
            TracksCompanion.insert(
              uuidId: 'u1',
              createdAt: 0,
              lastUpdated: 0,
              revision: 1,
            ),
          );
      await db
          .into(db.trackmetadata)
          .insert(TrackmetadataCompanion.insert(uuidId: 'u1'));
    });

    tearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });

    ProviderContainer scope() {
      return testContainer(
        db: db,
        sessionUrl: 'http://s',
        credentials: testCredentials,
        overrides: [
          httpClientProvider.overrideWithValue(
            MockClient((req) async {
              seen.add(_Seen(req.method, req.url, req.headers));
              return server(req);
            }),
          ),
          coverArtDiskCacheProvider.overrideWithValue(artCache),
          coverArtDirectoryProvider.overrideWithValue(dir),
          downloadDirectoryProvider.overrideWithValue(() async => dir),
          queueWarmServiceProvider.overrideWithValue(_NoWarmTimer()),
          streamQualityProvider.overrideWithValue('320'),
        ],
      );
    }

    /// Every sender that can carry the token, driven once. Each failure is
    /// expected (the server is not verified); only what went out counts.
    /// Answers the calls that wait at the gate, each with its error handled:
    /// unverified, they keep waiting until the gate closes.
    Future<List<Future<void>>> driveEverySender(ProviderContainer c) async {
      Future<void> quietly(FutureOr<Object?> Function() send) async {
        try {
          await send();
        } catch (_) {}
      }

      final api = c.read(apiClientProvider);
      await quietly(() => api.getJson(['tracks']));
      await quietly(() => c.read(boundApiClientProvider).getJson(['changes']));
      await quietly(() => c.read(tracksApiProvider).getTrack('u1'));
      await quietly(() => askTrackVia(c.read(tracksApiProvider), 'u1'));
      await quietly(() => c.read(jobsApiProvider).getJobs(uuidId: 'u1'));
      await quietly(() => c.read(jobsApiProvider).cancelJob(1));
      await quietly(() => c.read(conversionJobsProvider.notifier).refreshAll());
      await quietly(() => c.read(historyApiProvider).changes(after: 0));
      await quietly(
        () => c.read(settingsProvider.notifier).setStreamQualityFull('256'),
      );
      await quietly(() => c.read(localCoverArtStoreProvider).download(7));
      await quietly(
        () => c.read(downloadManagerProvider).enqueueTracks([
          const TrackUI(
            uuidId: 'u1',
            createdAt: 0,
            lastUpdated: 0,
            title: 't',
            artist: 'a',
            duration: 120,
            bitrateKbps: 320,
            sampleRateHz: 44100,
            channels: 2,
            hasAlbumArt: false,
          ),
        ], quality: '320'),
      );
      await quietly(() => revokeBestEffort(api));
      startCoverLoad(c.read(coverArtCacheProvider), 8);
      await quietly(
        () => c
            .read(coverArtCacheProvider)
            .resolveArtUri(hasAlbumArt: true, coverArtId: 9),
      );
      // The two senders that run on by themselves: the download worker and
      // the cover load.
      await _downloadSettled(c.read(downloadManagerProvider), 'u1');
      await artCache.lookedUp(8);

      // Library tools and uploads. The calls that
      // wait at the gate are not awaited (unverified, they keep waiting).
      final waiting = <Future<void>>[];
      void detached(Future<Object?> Function() send) =>
          waiting.add(send().then<void>((_) {}, onError: (Object _) {}));
      final tools = c.read(libraryToolsApiProvider);
      await quietly(() => tools.listJobs(waitForBinding: false));
      await quietly(() => tools.listDuplicates(waitForBinding: false));
      await quietly(() => tools.duplicateSummary(waitForBinding: false));
      detached(
        () => tools.preview(const [
          DeletionTargetDto(uuidId: 'u1', baseRevision: 1),
        ]),
      );
      detached(
        () => tools.createJob(
          DeletionJobRequestDto(
            operationUuid: '33333333-3333-4333-8333-333333333333',
            targets: const [DeletionTargetDto(uuidId: 'u1', baseRevision: 1)],
            confirmedCount: 1,
          ).toFrozenJson(),
        ),
      );
      detached(() => tools.getJob('33333333-3333-4333-8333-333333333333'));
      detached(() => tools.dismissPair('u1', 'u2'));
      final uploads = c.read(uploadsApiProvider);
      detached(uploads.listBatches);
      detached(() => uploads.getBatch('b1'));
      detached(() => uploads.getItem('i1'));
      detached(() => uploads.cancelItem('i1'));
      detached(uploads.usage);
      // It never waits at the gate, so it is awaited.
      await quietly(() => uploads.knownFiles([KnownFileQuery('0' * 64, 1)]));

      // Last.fm (no request reaches Last.fm itself:
      // these go to this app's server, here a mock).
      final lastfm = c.read(lastfmApiProvider);
      await quietly(lastfm.status);
      await quietly(() => lastfm.nowPlaying('u1'));
      detached(lastfm.connect);
      detached(lastfm.complete);
      detached(() => lastfm.enable('c1'));
      detached(lastfm.disconnect);
      return waiting;
    }

    /// The calls that wait at the gate: the gate closes (as at the end of
    /// the scope), then each has ended; the senders that did not wait have
    /// all finished in the tested verdict before this.
    Future<void> closeAndJoin(
      ProviderContainer c,
      List<Future<void>> waiting,
    ) async {
      c.read(serverBindingGateProvider).dispose();
      await Future.wait(waiting);
    }

    Future<void> launchWith(ProviderContainer c) async {
      await c.read(serverBindingGateProvider).startConnection('http://s');
    }

    test('the identity check fails (unverified)', () async {
      server = (req) async => switch (req.url.path) {
        '/' || '' => _json({'message': 'Healthy'}),
        '/app/info' => http.Response('boom', 500),
        _ => _json({}),
      };
      final c = scope();
      await launchWith(c);
      expect(c.read(serverBindingGateProvider).state, isA<BindingUnverified>());

      final waiting = await driveEverySender(c);
      expect(c.read(serverBindingGateProvider).state, isA<BindingUnverified>());
      await closeAndJoin(c, waiting);

      expect(
        seen.where((r) => r.url.path == '/app/info'),
        isNotEmpty,
        reason: 'the check itself went out, without the token',
      );
      expect(seen.where((r) => r.carriesToken), isEmpty, reason: '$seen');
    });

    test('a different server answers at the saved address', () async {
      server = (req) async => switch (req.url.path) {
        '/' || '' => _json({'message': 'Healthy'}),
        '/app/info' => _json({
          'server': {'instance_id': 'inst-OTHER'},
          'auth': {'version': 1, 'signup_enabled': false},
        }),
        _ => _json({}),
      };
      final c = scope();
      await launchWith(c);
      expect(
        c.read(serverBindingGateProvider).state,
        isA<BindingDifferentServer>(),
      );

      final waiting = await driveEverySender(c);
      expect(
        c.read(serverBindingGateProvider).state,
        isA<BindingDifferentServer>(),
      );
      await closeAndJoin(c, waiting);

      expect(seen.where((r) => r.carriesToken), isEmpty, reason: '$seen');
    });

    test('verified, but the app is offline', () async {
      server = (req) async => switch (req.url.path) {
        '/' || '' => _json({'message': 'Healthy'}),
        '/app/info' => _json({
          'server': {'instance_id': 'inst-A'},
          'auth': {'version': 1, 'signup_enabled': false},
        }),
        _ => _json({}),
      };
      final c = scope();
      await launchWith(c);
      expect(c.read(serverBindingGateProvider).state, isA<BindingVerified>());
      final offline = c.read(offlineModeProvider.notifier)..enterOffline();
      offline.cancelOfflinePolling();

      final waiting = await driveEverySender(c);
      expect(c.read(serverBindingGateProvider).state, isA<BindingVerified>());
      await closeAndJoin(c, waiting);

      expect(seen.where((r) => r.carriesToken), isEmpty, reason: '$seen');
    });

    test(
      'control: verified and online, the same senders do carry it',
      () async {
        server = (req) async => switch (req.url.path) {
          '/' || '' => _json({'message': 'Healthy'}),
          '/app/info' => _json({
            'server': {'instance_id': 'inst-A'},
            'auth': {'version': 1, 'signup_enabled': false},
          }),
          _ => _json({}),
        };
        final c = scope();
        await launchWith(c);
        expect(c.read(serverBindingGateProvider).state, isA<BindingVerified>());

        await Future.wait(await driveEverySender(c));

        final carried = {
          for (final r in seen.where((r) => r.carriesToken)) r.url.path,
        };
        expect(
          carried,
          containsAll([
            '/tracks', '/tracks/u1', '/jobs',
            // Library tools and uploads.
            '/tracks/deletions', '/tracks/duplicates/summary',
            '/tracks/uploads', '/tracks/uploads/b1', '/tracks/uploads/usage',
            '/tracks/uploads/known-files',
            // Last.fm settings on this app's server.
            '/settings/integrations/lastfm',
          ]),
          reason: 'the sweep reaches the token client: $seen',
        );
      },
    );
  });
}
