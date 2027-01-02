import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_issues.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/edit_sync_mutex.dart';

import 'edit_server.dart';
import 'library_seed.dart';
import 'server_binding.dart';
import 'test_container.dart';
import 'test_database.dart' show ListedArtists;
import 'test_offline.dart';
import 'test_sync_service.dart';
import 'upload_manager_harness.dart' show ManualTimers;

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

  /// An app over [db], online and signed in to [server]. A second one over the
  /// same database is the app started again. It asks about batches that run in
  /// the background when the test fires one of [timers].
  factory EditOutboxHarness.online(
    AppDatabase db,
    EditServer server, {
    ManualTimers? timers,
    List<Override> overrides = const [],
  }) => EditOutboxHarness(
    db,
    container: testContainer(
      db: db,
      api: server.http.client,
      offline: false,
      overrides: [
        autoVerifiedGateOverride(),
        editOutboxProvider.overrideWith((ref) {
          final outbox = EditOutbox(
            db: db,
            api: ref.read(tracksApiProvider),
            mutex: ref.read(editSyncMutexProvider),
            ref: ref,
            timer: (timers ?? ManualTimers()).call,
          );
          ref.onDispose(outbox.dispose);
          return outbox;
        }),
        ...overrides,
      ],
    ),
  );

  /// [EditOutboxHarness.online] with the library of [server].
  static Future<EditOutboxHarness> onServer(
    AppDatabase db,
    EditServer server, {
    ManualTimers? timers,
    List<Override> overrides = const [],
  }) async {
    await seedTestBinding(db);
    await seedLibrary(db, outboxLibrary);
    return EditOutboxHarness.online(
      db,
      server,
      timers: timers,
      overrides: overrides,
    );
  }

  /// [EditOutboxHarness.online] whose outbox is a [CountedOutbox].
  factory EditOutboxHarness.counted(AppDatabase db, EditServer server) =>
      EditOutboxHarness(
        db,
        container: testContainer(
          db: db,
          api: server.http.client,
          offline: false,
          overrides: [
            autoVerifiedGateOverride(),
            editOutboxProvider.overrideWith(CountedOutbox.new),
          ],
        ),
      );

  final AppDatabase db;
  final ProviderContainer container;

  EditOutbox get outbox => container.read(editOutboxProvider);

  set offline(bool value) =>
      (container.read(offlineModeProvider.notifier) as TestOffline).set(value);

  Future<void> sync() => container.read(trackSyncProvider.notifier).sync();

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

  /// Queues one edit of [tracks], each at revision 1 or at that of
  /// [revisions]; the batch's id.
  Future<String> editAll(
    CollectionScope target,
    List<String> tracks,
    Map<String, Object?> values, {
    EditWriteMode mode = EditWriteMode.dbOnly,
    Map<String, int> revisions = const {},
  }) async => (await outbox.enqueueBatch(
    target: target,
    tracks: [
      for (final t in tracks)
        BatchEditTrack(uuidId: t, baseRevision: revisions[t] ?? 1),
    ],
    edit: _edit(values),
    writeMode: mode,
  ))!;

  /// Queues the new name of an artist; the batch's id. The person agrees to the
  /// merge that this device says it is.
  Future<String> rename(ArtistScope artist, String newName) async {
    final previews = container.read(artistMergePreviewsProvider);
    return (await outbox.enqueueArtistRename(
      artist,
      newName,
      mergeWith: (await previews.read(artist, newName))?.into,
      writeMode: EditWriteMode.dbOnly,
    ))!;
  }

  /// Renames [theBand] to 'nonet', which is the name of another artist on
  /// [server] by the time it is sent: the rename asks whether to merge the two.
  /// The batch's id.
  Future<String> renameThatAsks(EditServer server) async {
    offline = true;
    final id = await rename(theBand, 'nonet');
    server.add(
      const SeedTrack(
        uuid: 'x',
        title: 'Nine',
        artistId: 3,
        artist: 'Nonet',
        albumId: 53,
        album: 'morning',
      ),
    );
    offline = false;
    await sync();
    await outbox.flush();
    return id;
  }

  /// A library sync that brings [tracks] as the server has them, in a change
  /// stream that has got to [revision].
  Future<void> syncTracks(List<SeedTrack> tracks, {int? revision}) async =>
      syncEntries(db, await seedTestBinding(db), [
        for (final track in tracks) seedTrackEntry(track, revision: revision),
      ]);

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

  /// What the edits wait for, as the person reads it.
  Future<List<String>> waitingSentences() =>
      db.watchEditSentences(PendingEditStatus.pending).first;

  /// The edits that need the person, as they are now.
  Future<List<EditIssue>> editIssues() {
    container
      ..listen(editIssuesProvider, (_, _) {})
      ..invalidate(editIssuesProvider);
    return container.read(editIssuesProvider.future);
  }

  /// What a batch asks of each of its tracks: (base, server's revision).
  Future<Map<String, (int?, int?)>> revisionsOf(String batchId) async {
    final id = (await batchEntry(batchId)).id;
    return {
      for (final t in await db.select(db.pendingBatchTracks).get())
        if (t.editId == id) t.uuidId: (t.baseRevision, t.serverRevision),
    };
  }

  /// Leaves a batch as one the server refused: taken back and rejected.
  Future<void> refuse(String batchId) async =>
      db.rejectEdit((await batchEntry(batchId)).id, 'Refused.');

  /// [refuse], and the person dismisses it: the batch is gone.
  Future<void> takeBack(String batchId) async {
    final id = (await batchEntry(batchId)).id;
    await refuse(batchId);
    await outbox.dismissRejected(id);
  }

  /// A track's revision, and whether its download is out of date.
  Future<({int? revision, bool staleDownload})> track(String uuid) async {
    final row = (await db.getTrackByUuid(uuid)).single;
    final track = TrackUI.fromQueryRow(row);
    return (revision: track.revision, staleDownload: track.isStaleDownload);
  }

  /// One field of a track as this device shows it.
  Future<Object?> shown(String uuid, String field) async =>
      (await db.readEditableColumns(uuid))[field];

  /// [shown] for each track of [outboxLibrary] this device has.
  Future<Map<String, Object?>> shownOnAll(String field) async => {
    for (final MapEntry(key: uuid, value: columns)
        in (await db.readEditableColumnsOf({
          for (final track in outboxLibrary) track.uuid,
        })).entries)
      uuid: columns[field],
  };

  /// The names in the list of artists, by id.
  Future<Map<int, String>> artists() async => {
    for (final row in await db.watchArtistsByName().first)
      row.read<int>('id'): row.read<String>('name'),
  };

  /// The artists and albums as their lists have them, and of each track the
  /// ids of its artist and album and its tags.
  Future<Map<String, Object?>> catalog() async => {
    'artists': await artists(),
    'albums': {
      for (final row
          in await db
              .selectAlbumList(
                ListQuery(kind: MediaKind.albums),
                orderBy: [AlbumOrderParameter(column: 'id')],
              )
              .get())
        row.read<int>('id'):
            '${row.read<String>('name')} by ${row.read<String>('artist')}',
    },
    'tracks': {
      for (final t in await db.select(db.trackmetadata).get())
        t.uuidId:
            '${t.artistId}/${t.albumId} '
            '${t.artist}, ${t.albumArtist}, ${t.album}',
    },
  };

  /// Name and year of each named album row, by id.
  Future<Map<int, (String?, int?)>> albumRows() async => {
    for (final row in await db.select(db.albums).get())
      if (!row.isSingleGrouping) row.id: (row.name, row.year),
  };

  /// The ids of the artists that [query] finds.
  Future<Set<int>> foundArtists(String query) async => {
    for (final row in (await db.getSearchResults(query)).artists)
      row.read<int>('id'),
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

/// Counts how often the queue was told to send its batches.
class CountedOutbox extends EditOutbox {
  CountedOutbox(Ref ref)
    : super(
        db: ref.read(databaseProvider),
        api: ref.read(tracksApiProvider),
        mutex: ref.read(editSyncMutexProvider),
        ref: ref,
      );

  int sends = 0;

  @override
  Future<void> sendBatches() {
    sends++;
    return super.sendBatches();
  }
}
