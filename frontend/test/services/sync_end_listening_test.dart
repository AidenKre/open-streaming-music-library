// How the parts of the app that act when a sync has ended learn of it.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:http/testing.dart';

import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart' show seedTrackRow;
import '../helpers/stub_track_sync.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _running = TrackSyncState(isSyncing: true, library: SyncingLine());

void main() {
  _onceTests();
  _downloadTests();
}

void _onceTests() {
  test('each run that ends is told once, and nothing else is', () async {
    final sync = RecordingTrackSync();
    final c = testContainer(
      overrides: [trackSyncProvider.overrideWith(() => sync)],
    );
    await c.read(trackSyncProvider.future);
    final told = <(TrackSyncState, TrackSyncState)>[];
    final listening = Provider<void>(
      (ref) =>
          listenForSyncEnd(ref, (running, end) => told.add((running, end))),
    );
    c.listen(listening, (_, _) {});
    const end = TrackSyncState(deletedTrackUuids: {'a'});
    const second = TrackSyncState(error: 'no');

    sync.set(const TrackSyncState(deletedTrackUuids: {'b'}));
    sync.set(_running);
    expect(told, isEmpty);
    sync.set(end);
    sync.set(const TrackSyncState());
    sync.set(_running);
    sync.set(second);

    expect(told, [(_running, end), (_running, second)]);
  });
}

void _downloadTests() {
  test('a removed track has its download deleted once, when its sync has '
      'ended', () async {
    final db = testDatabase();
    await seedTestBinding(db);
    await seedTrackRow(db, 'a');
    final folder = Directory.systemTemp.createTempSync('sync_end_');
    addTearDown(() => folder.deleteSync(recursive: true));
    await (db.update(db.tracks)..where((t) => t.uuidId.equals('a'))).write(
      TracksCompanion(filePath: Value('${folder.path}/a')),
    );
    final sync = RecordingTrackSync();
    final c = testContainer(
      db: db,
      api: testApiClient(
        'http://test',
        MockClient((request) async => throw StateError('no request')),
      ),
      offline: false,
      overrides: [
        autoVerifiedGateOverride(),
        trackSyncProvider.overrideWith(() => sync),
        coverArtDirectoryProvider.overrideWithValue(folder),
        downloadDirectoryProvider.overrideWithValue(() async => folder),
      ],
    );
    await c.read(trackSyncProvider.future);
    final version = c.read(downloadManagerProvider).downloadStatusVersion;
    final before = version.value;
    final deleted = Completer<void>();
    void onChange() => deleted.complete();
    version.addListener(onChange);

    sync.set(_running);
    sync.set(const TrackSyncState(deletedTrackUuids: {'a'}));
    await deleted.future;
    version.removeListener(onChange);
    sync.set(_running);
    await pumpEventQueue();

    final track = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('a'))).getSingle();
    expect(track.filePath, isNull);
    expect(version.value, before + 1);
  });
}
