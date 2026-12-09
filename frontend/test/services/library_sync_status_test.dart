import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import '../helpers/server_binding.dart';
import '../helpers/stub_track_sync.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

/// The bounded initial-sync feedback reads one model status.
void main() {
  Future<(ProviderContainer, RecordingTrackSync, TestOffline)> make(
    TrackSyncState initial, {
    bool offline = false,
  }) async {
    final sync = RecordingTrackSync(initial: initial);
    final off = TestOffline(offline);
    final c = ProviderContainer(
      overrides: [
        trackSyncProvider.overrideWith(() => sync),
        offlineModeProvider.overrideWith(() => off),
      ],
    );
    addTearDown(c.dispose);
    await c.read(trackSyncProvider.future);
    return (c, sync, off);
  }

  test('idle before the first sync result (unknown is not a failure)', () {
    final c = ProviderContainer(
      overrides: [offlineModeProvider.overrideWith(() => TestOffline(false))],
    );
    addTearDown(c.dispose);
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.idle);
  });

  // The status follows LIBRARY syncs only (not any guarded run, incl. a
  // conflict's single-track refresh).
  test('syncing, failed, then idle after a good library sync', () async {
    final (c, sync, _) = await make(
      const TrackSyncState(isSyncing: true, librarySyncing: true),
    );
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.syncing);
    sync.set(const TrackSyncState(error: 'boom', libraryError: 'boom'));
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.failed);
    sync.set(const TrackSyncState());
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.idle);
  });

  // A restored server is its own status.
  test('a library sync that found the server restored: serverRestored, '
      'offline idle', () async {
    final (c, sync, off) = await make(
      const TrackSyncState(
        error: 'boom',
        libraryError: 'boom',
        libraryServerRestored: true,
      ),
    );
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.serverRestored);
    off.set(true);
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.idle);
    off.set(false);
    sync.set(const TrackSyncState(error: 'boom', libraryError: 'boom'));
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.failed);
  });

  test('a single-track refresh neither shows progress nor an error', () async {
    final (c, sync, _) = await make(const TrackSyncState(isSyncing: true));
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.idle);
    sync.set(const TrackSyncState(error: 'refresh failed'));
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.idle);
  });

  test('offline: idle (the offline banner explains; no Retry)', () async {
    final (c, _, off) = await make(
      const TrackSyncState(error: 'boom', libraryError: 'boom'),
      offline: true,
    );
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.idle);
    off.set(false);
    expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.failed);
  });

  // A library sync the server refused with `retryable: false` and a
  // sentence of its own: that sentence, only while the status is failed.
  group('the server\'s sentence for a refusal a retry cannot help', () {
    const sentence =
        "This account's music folder on the server is not "
        "usable. The server's admin needs to fix it.";
    const refused = TrackSyncState(
      error: 'refused',
      libraryError: 'refused',
      libraryRefusal: sentence,
    );

    test('the sentence for a non-retryable refusal; null for an ordinary '
        'failure', () async {
      final (c, sync, _) = await make(refused);
      expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.failed);
      expect(c.read(librarySyncRefusalProvider), sentence);
      sync.set(const TrackSyncState(error: 'boom', libraryError: 'boom'));
      expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.failed);
      expect(c.read(librarySyncRefusalProvider), isNull);
    });

    test('null offline', () async {
      final (c, _, off) = await make(refused, offline: true);
      expect(c.read(librarySyncRefusalProvider), isNull);
      off.set(false);
      expect(c.read(librarySyncRefusalProvider), sentence);
    });

    test('null while a sync runs, and after a later success', () async {
      final (c, sync, _) = await make(refused);
      sync.set(
        const TrackSyncState(
          isSyncing: true,
          librarySyncing: true,
          libraryRefusal: sentence,
        ),
      );
      expect(c.read(librarySyncRefusalProvider), isNull);
      sync.set(const TrackSyncState(libraryRefusal: sentence));
      expect(c.read(librarySyncStatusProvider), LibrarySyncStatus.idle);
      expect(c.read(librarySyncRefusalProvider), isNull);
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
        const TrackSyncState(isSyncing: true, librarySyncing: true),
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
