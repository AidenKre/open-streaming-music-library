import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/download/download_paths.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/storage/backup_exclusion.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

/// The paths the app asked to keep out of backup.
final _asked = <String>[];

late Directory _files;

String get _tracks => p.join(_files.path, 'tracks');
String get _covers => p.join(_files.path, 'cover_art');

void _answer(Future<Object?> Function() reply) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(backupChannel, (call) {
          expect(call.method, 'excludeFromBackup');
          _asked.add(call.arguments as String);
          return reply();
        });

void _noNativeSide() => TestDefaultBinaryMessengerBinding
    .instance
    .defaultBinaryMessenger
    .setMockMethodCallHandler(backupChannel, null);

final _apiClient = testApiClient(
  'http://test:8080',
  MockClient(
    (_) async => http.Response.bytes(
      [1, 2, 3, 4],
      200,
      headers: {'x-audio-extension': 'm4a'},
    ),
  ),
);

Future<LocalCoverArtStore> _covering() => LocalCoverArtStore.create(
  apiClient: _apiClient,
  directoryProvider: () async => _files,
);

Future<void> _waitForFinish(DownloadManager manager) {
  bool done() => !manager.snapshot().any((j) => j.isActive || j.isQueued);
  if (done()) return Future.value();
  final finished = Completer<void>();
  void check() {
    if (!done() || finished.isCompleted) return;
    manager.removeListener(check);
    finished.complete();
  }

  manager.addListener(check);
  return finished.future;
}

Future<DownloadManager> _manager(AppDatabase db) async {
  final manager = DownloadManager(
    apiClient: _apiClient,
    db: db,
    coverArtStore: await _covering(),
    directoryProvider: () async => _files,
  );
  addTearDown(manager.dispose);
  return manager;
}

/// Downloads the track `u1` and returns its stored file name.
Future<String?> _download(AppDatabase db, DownloadManager manager) async {
  await db
      .into(db.tracks)
      .insertOnConflictUpdate(
        TracksCompanion.insert(
          uuidId: 'u1',
          createdAt: 0,
          lastUpdated: 0,
          revision: 1,
        ),
      );
  await manager.enqueueTracks([
    TrackUI(
      uuidId: 'u1',
      createdAt: 0,
      lastUpdated: 0,
      duration: 120,
      bitrateKbps: 320,
      sampleRateHz: 44100,
      channels: 2,
      hasAlbumArt: false,
    ),
  ], quality: '320');
  await _waitForFinish(manager);
  final row = await db.select(db.tracks).getSingle();
  return row.filePath;
}

void _askingTests() {
  test('asks for the folder on iPhone and iPad', () async {
    await excludeFromBackup(_files);
    expect(_asked, [_files.path]);
  });

  test('asks for nothing on other platforms', () async {
    await Directory(_tracks).create();
    for (final platform in TargetPlatform.values) {
      if (platform == TargetPlatform.iOS) continue;
      debugDefaultTargetPlatformOverride = platform;
      await excludeDownloadsFromBackup(_files);
      await makeDownloadsFolder(Directory(_tracks));
      await _covering();
    }
    expect(_asked, isEmpty);
  });

  test('a refused, failed or missing call does not throw', () async {
    _answer(() async => false);
    await excludeFromBackup(_files);
    _answer(() async => throw PlatformException(code: 'no'));
    await excludeFromBackup(_files);
    expect(_asked, hasLength(2));
    _noNativeSide();
    await excludeFromBackup(_files);
  });
}

void _folderTests() {
  test('downloads are marked at launch when there are any', () async {
    await excludeDownloadsFromBackup(_files);
    expect(_asked, isEmpty);
    await Directory(_tracks).create();
    await excludeDownloadsFromBackup(_files);
    await excludeDownloadsFromBackup(_files);
    expect(_asked, [_tracks, _tracks]);
  });

  test('the cover folder is marked at every launch and when made '
      'again', () async {
    await _covering();
    await _covering();
    await Directory(_covers).delete();
    await _covering();
    expect(_asked, [_covers, _covers, _covers]);
    expect(Directory(_covers).existsSync(), isTrue);
  });
}

void _downloadTests() {
  late AppDatabase db;

  setUp(() async {
    db = testDatabase();
    await seedTestBinding(db);
  });

  tearDown(() => db.close());

  test('the downloads folder is marked when made, and again after a reset '
      'removed it', () async {
    final manager = await _manager(db);
    await _download(db, manager);
    expect(_asked.where((path) => path == _tracks), hasLength(1));

    await manager.resetAndDeleteFiles();
    expect(Directory(_tracks).existsSync(), isFalse);
    await seedTestBinding(db);
    await _download(db, manager);
    expect(_asked.where((path) => path == _tracks), hasLength(2));
  });

  test('a failed marking does not stop a download', () async {
    _answer(() async => throw PlatformException(code: 'no'));
    final stored = await _download(db, await _manager(db));
    expect(stored, 'u1.m4a');
    expect(File(p.join(_tracks, stored)).existsSync(), isTrue);
    expect(_asked, contains(_tracks));
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    _files = await Directory.systemTemp.createTemp('backup_exclusion_test_');
    _asked.clear();
    _answer(() async => true);
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    _noNativeSide();
    await _files.delete(recursive: true);
  });

  group('excludeFromBackup', _askingTests);
  group('the two folders', _folderTests);
  group('a download', _downloadTests);
}
