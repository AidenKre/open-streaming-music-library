import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/ui/edit_controller.dart';

import '../helpers/server_binding.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

/// Get Info's save rules.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = testDatabase();
    await seedTestBinding(db); // queue/outbox writes are fenced
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'u1',
        title: 'Song',
        artistId: 1,
        artist: 'Abba',
        albumId: 1,
        album: 'Arrival',
      ),
    ]);
    c = testContainer(db: db); // disposed before the database is closed
  });

  EditOutbox outbox() => c.read(editOutboxProvider);
  Future<void> queued(String writeMode) => db.customStatement(
    "INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, "
    "updated_at) VALUES ('u1', '{}', '$writeMode', 'pending', 0)",
  );

  group('planSave', () {
    test('a DB-only save with no edited field is a no-op', () async {
      expect(
        await outbox().planSave(
          'u1',
          const MetadataEdit.empty(),
          EditWriteMode.dbOnly,
        ),
        EditSavePlan.noChanges,
      );
    });

    test(
      'a master-file write needs confirmation, even with no field edits',
      () async {
        expect(
          await outbox().planSave(
            'u1',
            const MetadataEdit.empty(),
            EditWriteMode.dbAndMaster,
          ),
          EditSavePlan.confirmMasterWrite,
        );
      },
    );

    test('a DB-only save escalates to a confirmed master write when one is '
        'already queued', () async {
      await queued('db_and_master');
      expect(
        await outbox().planSave(
          'u1',
          const MetadataEdit.empty().set('title', 'X'),
          EditWriteMode.dbOnly,
        ),
        EditSavePlan.confirmMasterWrite,
      );
    });

    test('an edited DB-only save is ready', () async {
      expect(
        await outbox().planSave(
          'u1',
          const MetadataEdit.empty().set('title', 'X'),
          EditWriteMode.dbOnly,
        ),
        EditSavePlan.ready,
      );
    });
  });

  test(
    'a queued master write is reported (Get info reopens with it on)',
    () async {
      expect(await outbox().hasPendingMasterWrite('u1'), isFalse);
      await queued('db_and_master');
      expect(await outbox().hasPendingMasterWrite('u1'), isTrue);
    },
  );

  test('field suggestions come from the matching column', () async {
    expect(await outbox().fieldSuggestions('artist', 'ab'), ['Abba']);
    expect(await outbox().fieldSuggestions('album_artist', 'ab'), ['Abba']);
    expect(await outbox().fieldSuggestions('album', 'arr'), ['Arrival']);
    expect(await outbox().fieldSuggestions('title', 'so'), isEmpty);
  });

  // The outbox resolves every field the model says offers suggestions.
  test('every field with suggestions gets them from the library', () async {
    await db.customStatement(
      "UPDATE trackmetadata SET album_artist = 'Abba', genre = 'Pop' "
      "WHERE uuid_id = 'u1'",
    );
    const prefixes = {
      'artist': 'ab',
      'album_artist': 'ab',
      'album': 'arr',
      'genre': 'po',
    };
    expect(prefixes.keys.toSet(), suggestedEditableFields);
    for (final key in suggestedEditableFields) {
      expect(
        await outbox().fieldSuggestions(key, prefixes[key]!),
        isNotEmpty,
        reason: key,
      );
    }
  });

  test('submit queues the edit and starts a flush', () async {
    final spy = _FlushSpy(c);
    await spy.submit(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'X'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 3,
    );
    expect(spy.flushes, 1);
    final row = await db.select(db.pendingEdits).getSingle();
    expect(row.baseRevision, 3);
  });

  for (final offline in [false, true]) {
    test(
      'EditController reports where a submit stands (offline=$offline)',
      () async {
        final c2 = testContainer(
          db: db,
          offline: offline,
          overrides: [
            editOutboxProvider.overrideWith((ref) => _FlushSpy.forRef(ref, db)),
          ],
        );
        final result = await c2
            .read(editControlsProvider)
            .submit(
              _track,
              const MetadataEdit.empty().set('title', 'X'),
              EditWriteMode.dbOnly,
            );
        expect(result, offline ? EditSubmitted.offline : EditSubmitted.online);
      },
    );
  }
}

const _track = TrackUI(
  uuidId: 'u1',
  createdAt: 0,
  lastUpdated: 0,
  revision: 3,
  duration: 1,
  bitrateKbps: null,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

/// The real outbox with flush() counted (no network).
class _FlushSpy extends EditOutbox {
  _FlushSpy(ProviderContainer c)
    : super(
        db: c.read(databaseProvider),
        api: c.read(tracksApiProvider),
        mutex: c.read(editSyncMutexProvider),
        ref: c.read(_refProvider),
      );
  _FlushSpy.forRef(Ref ref, AppDatabase db)
    : super(
        db: db,
        api: ref.read(tracksApiProvider),
        mutex: ref.read(editSyncMutexProvider),
        ref: ref,
      );
  int flushes = 0;
  @override
  Future<void> flush() async => flushes++;
}

final _refProvider = Provider<Ref>((ref) => ref);
