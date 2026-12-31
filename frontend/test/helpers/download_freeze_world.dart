import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/download/download_guards.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'run_async_until.dart';
import 'test_database.dart';
import 'upload_manager_harness.dart' show ManualTimers;

/// A sink consumer of a full device: it refuses the first bytes it is given
/// with the error a write then throws.
class FullDevice implements StreamConsumer<List<int>> {
  @override
  Future<void> addStream(Stream<List<int>> stream) {
    final done = Completer<void>();
    late final StreamSubscription<List<int>> subscription;
    subscription = stream.listen((_) {
      unawaited(subscription.cancel());
      done.completeError(
        const FileSystemException(
          'writeFrom failed',
          '',
          OSError('No space left on device', 28),
        ),
      );
    }, onDone: done.complete);
    return done.future;
  }

  @override
  Future<void> close() async {}
}

/// Download managers over one database and files folder, with timers fired by
/// hand, a server a test scripts and a device a test can fill.
class DownloadFreezeWorld {
  DownloadFreezeWorld._(this.db, this.folder);

  final AppDatabase db;
  final Directory folder;
  final timers = ManualTimers();

  /// Whether a partial file's writes find no room.
  bool full = false;
  int requests = 0;
  int networkFailures = 0;

  /// The body of the next responses; three bytes when null.
  Stream<List<int>> Function()? body;

  static Future<DownloadFreezeWorld> create() async {
    final folder = await Directory.systemTemp.createTemp('download_freeze_');
    final db = testDatabase();
    addTearDown(() => folder.delete(recursive: true));
    return DownloadFreezeWorld._(db, folder);
  }

  ApiClient _api() => testApiClient(
    'http://test:8080',
    MockClient.streaming((request, _) async {
      requests++;
      final scripted = body;
      return http.StreamedResponse(
        scripted == null ? Stream.value([1, 2, 3]) : scripted(),
        200,
        headers: {'x-audio-extension': 'm4a'},
      );
    }),
  );

  Future<LocalCoverArtStore> _covers(ApiClient api) =>
      LocalCoverArtStore.create(
        directoryProvider: () async => folder,
        apiClient: api,
      );

  TrackDownloader _downloader(ApiClient api, LocalCoverArtStore covers) =>
      TrackDownloader(
        db: db,
        coverArtStore: covers,
        directoryProvider: () async => folder,
        apiClient: api,
        guards: DownloadGuards(startTimer: timers.call),
        onNetworkFailure: () => networkFailures++,
        openPartial: (partial) async {
          await partial.create();
          return full ? IOSink(FullDevice()) : partial.openWrite();
        },
      );

  Future<TrackDownloader> downloader() async {
    final api = _api();
    return _downloader(api, await _covers(api));
  }

  Future<DownloadManager> manager() async {
    final api = _api();
    final covers = await _covers(api);
    final manager = DownloadManager(
      db: db,
      coverArtStore: covers,
      directoryProvider: () async => folder,
      apiClient: api,
      guards: DownloadGuards(startTimer: timers.call),
      downloader: _downloader(api, covers),
    );
    addTearDown(manager.dispose);
    return manager;
  }

  Future<TrackUI> track(String uuid, {String? filePath}) async {
    await db
        .into(db.tracks)
        .insert(
          TracksCompanion.insert(
            uuidId: uuid,
            createdAt: 0,
            lastUpdated: 0,
            revision: 1,
            filePath: Value(filePath),
          ),
        );
    return TrackUI(
      uuidId: uuid,
      createdAt: 0,
      lastUpdated: 0,
      duration: 120,
      bitrateKbps: 320,
      sampleRateHz: 44100,
      channels: 2,
      hasAlbumArt: false,
      filePath: filePath,
    );
  }

  Future<Track> row(String uuid) =>
      (db.select(db.tracks)..where((t) => t.uuidId.equals(uuid))).getSingle();

  List<String> files() {
    final tracks = Directory('${folder.path}/tracks');
    return tracks.existsSync()
        ? [for (final f in tracks.listSync()) f.uri.pathSegments.last]
        : const [];
  }
}

/// The first state of [manager] in which [matches] holds.
Future<void> downloadsAre(
  DownloadManager manager,
  bool Function(DownloadQueueState state) matches,
) => waitForEmission<DownloadQueueState>(
  subscribe: (onValue) {
    void listener() => onValue(manager.state);
    manager.addListener(listener);
    onValue(manager.state);
    return () => manager.removeListener(listener);
  },
  matches: matches,
);
