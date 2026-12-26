import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import '../helpers/library_sync_container.dart';
import '../helpers/server_binding.dart';
import '../helpers/stub_track_sync.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

/// The bounded initial-sync feedback reads one line of the model.
void main() {
  test('idle before the first sync result (unknown is not a failure)', () {
    final c = ProviderContainer(
      overrides: [offlineModeProvider.overrideWith(() => TestOffline(false))],
    );
    addTearDown(c.dispose);
    expect(c.read(syncLineProvider), const NoSyncLine());
  });

  // The line follows LIBRARY syncs only (not any guarded run, incl. a
  // conflict's single-track refresh).
  test('syncing, failed, then idle after a good library sync', () async {
    final (c, sync, _) = await librarySyncContainer(
      const TrackSyncState(isSyncing: true, library: SyncingLine()),
    );
    expect(c.read(syncLineProvider), const SyncingLine());
    sync.set(const TrackSyncState(error: 'boom', library: SyncFailedLine()));
    expect(c.read(syncLineProvider), const SyncFailedLine());
    sync.set(const TrackSyncState());
    expect(c.read(syncLineProvider), const NoSyncLine());
  });

  // A restored server has a line of its own.
  test('a library sync that found the server restored says so, '
      'and nothing offline', () async {
    final (c, sync, off) = await librarySyncContainer(
      const TrackSyncState(error: 'boom', library: ServerRestoredLine()),
    );
    expect(c.read(syncLineProvider), const ServerRestoredLine());
    off.set(true);
    expect(c.read(syncLineProvider), const NoSyncLine());
    off.set(false);
    sync.set(const TrackSyncState(error: 'boom', library: SyncFailedLine()));
    expect(c.read(syncLineProvider), const SyncFailedLine());
  });

  test('a single-track refresh neither shows progress nor an error', () async {
    final (c, sync, _) = await librarySyncContainer(
      const TrackSyncState(isSyncing: true),
    );
    expect(c.read(syncLineProvider), const NoSyncLine());
    sync.set(const TrackSyncState(error: 'refresh failed'));
    expect(c.read(syncLineProvider), const NoSyncLine());
  });

  test('offline: idle (the offline banner explains; no Retry)', () async {
    final (c, _, off) = await librarySyncContainer(
      const TrackSyncState(error: 'boom', library: SyncFailedLine()),
      offline: true,
    );
    expect(c.read(syncLineProvider), const NoSyncLine());
    off.set(false);
    expect(c.read(syncLineProvider), const SyncFailedLine());
  });

  // A library sync the server refused with `retryable: false` and a
  // sentence of its own: that sentence, only until another sync runs.
  group('the server\'s sentence for a refusal a retry cannot help', () {
    const sentence =
        "This account's music folder on the server is not "
        "usable. The server's admin needs to fix it.";
    const refused = TrackSyncState(
      error: 'refused',
      library: SyncRefusedLine(sentence),
    );

    test('the sentence for a non-retryable refusal; the common line for an '
        'ordinary failure', () async {
      final (c, sync, _) = await librarySyncContainer(refused);
      expect(c.read(syncLineProvider), const SyncRefusedLine(sentence));
      sync.set(const TrackSyncState(error: 'boom', library: SyncFailedLine()));
      expect(c.read(syncLineProvider), const SyncFailedLine());
    });

    test('nothing offline', () async {
      final (c, _, off) = await librarySyncContainer(refused, offline: true);
      expect(c.read(syncLineProvider), const NoSyncLine());
      off.set(false);
      expect(c.read(syncLineProvider), const SyncRefusedLine(sentence));
    });

    test('gone while a sync runs, and after a later success', () async {
      final (c, sync, _) = await librarySyncContainer(refused);
      sync.set(const TrackSyncState(isSyncing: true, library: SyncingLine()));
      expect(c.read(syncLineProvider), const SyncingLine());
      sync.set(const TrackSyncState());
      expect(c.read(syncLineProvider), const NoSyncLine());
    });
  });

  // An empty device library is an empty library only once a complete
  // library sync has finished while this device is bound to this server
  // and user (the stored marker; a log-out keeps it).
  group('a complete library sync has finished on this device', () {
    late AppDatabase db;
    setUp(() => db = testDatabase());

    Future<(ProviderContainer, RecordingTrackSync)> make(
      TrackSyncState initial,
    ) async {
      final sync = RecordingTrackSync(initial: initial);
      final c = testContainer(
        db: db,
        overrides: [trackSyncProvider.overrideWith(() => sync)],
      );
      c.listen(libraryCatalogSyncedProvider, (_, _) {});
      await c.read(trackSyncProvider.future);
      return (c, sync);
    }

    test('no binding: no', () async {
      final (c, _) = await make(const TrackSyncState());
      expect(await c.read(libraryCatalogSyncedProvider.future), isFalse);
    });

    test('signed in, no complete sync yet: no', () async {
      await seedTestBinding(db);
      final (c, _) = await make(const TrackSyncState());
      expect(await c.read(libraryCatalogSyncedProvider.future), isFalse);
    });

    test('a complete sync finished: yes', () async {
      await seedTestBinding(db, reconciled: true);
      final (c, _) = await make(const TrackSyncState());
      expect(await c.read(libraryCatalogSyncedProvider.future), isTrue);
    });

    test('read again when a library sync ends', () async {
      await seedTestBinding(db);
      final (c, sync) = await make(
        const TrackSyncState(isSyncing: true, library: SyncingLine()),
      );
      expect(await c.read(libraryCatalogSyncedProvider.future), isFalse);
      // The sync's final page stores the marker; then the sync ends.
      await db
          .update(db.serverBinding)
          .write(
            const ServerBindingCompanion(
              catalogReconciledAtBinding: Value(true),
            ),
          );
      sync.set(const TrackSyncState());
      expect(await c.read(libraryCatalogSyncedProvider.future), isTrue);
    });
  });
}
