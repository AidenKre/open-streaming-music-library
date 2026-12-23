import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/edit_outbox.dart';

import 'library_seed.dart';
import 'server_binding.dart';
import 'test_container.dart';

/// The artist of [outboxLibrary], and its album rows.
const theBand = ArtistScope(artistId: 7);
const firstAlbum = AlbumScope(artistId: 7, albumId: 3);
const otherAlbum = AlbumScope(artistId: 7, albumId: 2);
const singles = AlbumScope(artistId: 7, albumId: 9);

/// [firstAlbum] 'Morning' (1970) with tracks 'b' and 'a', [otherAlbum]
/// 'Evening' (1980) with 'c', and [singles] with 's'.
const outboxLibrary = [
  SeedTrack(
    uuid: 'b',
    title: 'Dawn',
    artistId: 7,
    artist: 'The Band',
    albumId: 3,
    album: 'Morning',
    albumYear: 1970,
  ),
  SeedTrack(
    uuid: 'a',
    title: 'Noon',
    artistId: 7,
    artist: 'The Band',
    albumId: 3,
    album: 'Morning',
  ),
  SeedTrack(
    uuid: 'c',
    title: 'Dusk',
    artistId: 7,
    artist: 'The Band',
    albumId: 2,
    album: 'Evening',
    albumYear: 1980,
  ),
  SeedTrack(
    uuid: 's',
    title: 'Alone',
    artistId: 7,
    artist: 'The Band',
    albumId: 9,
    albumIsSingles: true,
  ),
];

/// The real edit outbox over a database with a session's binding and
/// [outboxLibrary], and what a test reads of it.
class EditOutboxHarness {
  EditOutboxHarness(this.db, {ProviderContainer? container})
    : container = container ?? testContainer(db: db, offline: true);

  static Future<EditOutboxHarness> seeded(
    AppDatabase db, {
    ProviderContainer? container,
  }) async {
    await seedTestBinding(db);
    await seedLibrary(db, outboxLibrary);
    return EditOutboxHarness(db, container: container);
  }

  final AppDatabase db;
  final ProviderContainer container;

  EditOutbox get outbox => container.read(editOutboxProvider);

  Future<void> editTrack(
    String uuid,
    Map<String, Object?> values, {
    EditWriteMode mode = EditWriteMode.dbOnly,
    int? baseRevision = 1,
  }) => outbox.enqueue(
    uuidId: uuid,
    edit: _edit(values),
    writeMode: mode,
    baseRevision: baseRevision,
  );

  /// Queues one edit of [tracks] (each at revision 1); the batch's id.
  Future<String> editAll(
    CollectionScope target,
    List<String> tracks,
    Map<String, Object?> values, {
    EditWriteMode mode = EditWriteMode.dbOnly,
  }) async => (await outbox.enqueueBatch(
    target: target,
    tracks: [
      for (final t in tracks) BatchEditTrack(uuidId: t, baseRevision: 1),
    ],
    edit: _edit(values),
    writeMode: mode,
  ))!;

  MetadataEdit _edit(Map<String, Object?> values) => values.entries.fold(
    const MetadataEdit.empty(),
    (edit, e) => edit.set(e.key, e.value),
  );

  /// The queue in its order.
  Future<List<PendingEdit>> entries() => (db.select(
    db.pendingEdits,
  )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();

  Future<PendingEdit> batchEntry(String batchId) async =>
      (await entries()).singleWhere((e) => e.batchId == batchId);

  /// Leaves a batch as one the server refused: taken back and rejected.
  Future<void> refuse(String batchId) async {
    await db.takeBackEdit(await batchEntry(batchId));
    await (db.update(
      db.pendingEdits,
    )..where((t) => t.batchId.equals(batchId))).write(
      const PendingEditsCompanion(status: Value(PendingEditStatus.rejected)),
    );
  }

  /// One field of a track as this device shows it.
  Future<Object?> shown(String uuid, String field) async =>
      (await db.readEditableColumns(uuid))[field];

  /// Name and year of each named album row, by id.
  Future<Map<int, (String?, int?)>> albumRows() async => {
    for (final row in await db.select(db.albums).get())
      if (!row.isSingleGrouping) row.id: (row.name, row.year),
  };

  /// The ids of the albums that [query] finds.
  Future<Set<int>> foundAlbums(String query) async => {
    for (final row in (await db.getSearchResults(query)).albums)
      row.read<int>('id'),
  };

  /// The tracks that [query] finds.
  Future<Set<String>> foundTracks(String query) async => {
    for (final row in (await db.getSearchResults(query)).tracks)
      row.read<String>('uuid_id'),
  };
}
