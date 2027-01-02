import 'dart:developer' as developer;

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/database/statement_ids.dart';
import 'package:frontend/models/dto/change_entry_dto.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/dto/get_changes_response_dto.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';

class SyncResult {
  final Set<int> affectedQueueSessionIds;
  final Set<String> deletedTrackUuids;

  /// Sessions of [affectedQueueSessionIds] whose removed current item was the
  /// end of the queue with no wrap: playback there must stop.
  final Set<int> endedQueueSessionIds;

  const SyncResult({
    this.affectedQueueSessionIds = const {},
    this.deletedTrackUuids = const {},
    this.endedQueueSessionIds = const {},
  });
}

/// Drives revision-based incremental sync: pages the `/changes` stream,
/// applies the interleaved upsert/delete entries into the local database in
/// revision order, advances the watermark, and updates the search entries of
/// the tracks each page changed, in that page's transaction.
///
/// Every local write is fenced by [bindingToken], the `local_binding_id`
/// captured when the sync task started: once a reset deletes or a re-bind
/// replaces the binding row, a late write throws [BindingFencedException]
/// and changes nothing.
class SyncService {
  final AppDatabase _db;
  final TracksApi _api;
  final QueueRepository _queueRepo;
  final String _bindingToken;
  final ServerBindingRepository _binding;
  final SyncCursorStore _cursors;
  final OwnedFileCleanup _ownedCleanup;

  /// Null leaves stored covers untouched.
  final Future<void> Function(
    Iterable<int> ids,
    Future<bool> Function(int id) inUse,
  )?
  _removeUnusedCovers;

  SyncService({
    required AppDatabase db,
    required TracksApi api,
    required QueueRepository queueRepository,
    required String bindingToken,
    required OwnedFileCleanup ownedFileCleanup,
    Future<void> Function(
      Iterable<int> ids,
      Future<bool> Function(int id) inUse,
    )?
    removeUnusedCovers,
  }) : _db = db,
       _api = api,
       _queueRepo = queueRepository,
       _bindingToken = bindingToken,
       _binding = ServerBindingRepository(db),
       _cursors = SyncCursorStore(db),
       _removeUnusedCovers = removeUnusedCovers,
       _ownedCleanup = ownedFileCleanup;

  /// The binding token this run's writes are fenced by, for work sharing the
  /// run's critical section (the edit outbox flush).
  String get bindingToken => _bindingToken;

  final _committed = _SyncEffects();

  /// What this service's runs have changed and COMMITTED so far. Each page /
  /// refetch collects into its own effects and merges here only after its
  /// fenced transaction returned, so a refused or rolled-back page never
  /// leaks. A caller reads this after a failure to publish what an earlier
  /// page did change.
  SyncResult get committedChanges => SyncResult(
    affectedQueueSessionIds: Set.unmodifiable(
      _committed.affectedQueueSessionIds,
    ),
    deletedTrackUuids: Set.unmodifiable(_committed.deletedTrackUuids),
    endedQueueSessionIds: Set.unmodifiable(_committed.endedSessionIds),
  );

  Future<SyncResult> syncChanges() async {
    // The catalog watermark (last monotonic revision applied) lives in
    // `sync_cursors.catalog`.
    final place = await _cursors.place(SyncStream.catalog);
    // Each page updates its own search entries in the transaction that saves
    // it, so a sync that saved nothing touches no search table, and one that
    // fails or is killed after a page leaves that page's tracks searchable.
    await _applyPages(place);
    return committedChanges;
  }

  Future<void> _applyPages(SyncPlace place) async {
    // Page through the revision-ordered change stream. Upserts and deletes
    // interleave by revision; apply them in order so a later delete of a
    // uuid wins over an earlier upsert. Each page and its cursor advance
    // commit in one fenced transaction, so a crash or failure mid-page
    // resumes from the last committed page.
    while (true) {
      final requestedAfter = place.value;
      final response = await _api.getChangesPage(
        afterRevision: requestedAfter,
        startMark: place.startMark,
      );
      // Compare with the `after` this request sent, never with the cursor
      // after applying.
      if (response.isRestored || response.latestRevision < requestedAfter) {
        await _refuseRestoredServer(response, requestedAfter: requestedAfter);
      }
      final cursor = response.nextCursor;
      final lastAppliedRevision = response.changes.isEmpty
          ? null
          : response.changes.last.revision;
      if (cursor != null &&
          (cursor <= requestedAfter ||
              (lastAppliedRevision != null && cursor < lastAppliedRevision))) {
        throw FormatException(
          'Invalid non-advancing changes cursor: $cursor after $requestedAfter',
        );
      }
      // More pages remain: advance by the server's cursor (the highest
      // revision it consumed) rather than the last applied entry: a row may
      // have been concurrently deleted mid-read and dropped from `changes`,
      // and trusting the cursor both avoids stalling and is a safe watermark
      // (that row's delete carries a higher revision and arrives later).
      // Final page: the highest revision actually seen, if any.
      final newCursor = cursor ?? lastAppliedRevision;
      final page = _SyncEffects();
      await _binding.runFenced(
        _bindingToken,
        servedBy: response.servedBy,
        () async {
          final searchBefore = await _readSearchBefore(
            {for (final e in response.changes) e.uuidId},
            upserted: [for (final e in response.changes) ?e.track],
          );
          await _applyChanges(response.changes, page);
          await _updateSearchIndex(
            searchBefore,
            parentsPruned: page.parentRowsPruned > 0,
          );
          await _db.spellWaitingRenames();
          // Without a change the mark stays too: this device holds nothing that
          // an older copy of the server could lack.
          if (newCursor != null) {
            await _cursors.write(
              SyncStream.catalog,
              newCursor,
              startMark: response.startMark,
            );
          }
          // Final page: the first complete catalog sync since binding,
          // committed with that page.
          if (cursor == null) {
            await _binding.markCatalogReconciledInTransaction();
          }
        },
      );
      // The page is committed: only now do its changes count.
      _committed.addCommitted(page);
      // Only once the deletes are committed.
      await _attemptOwnedCleanup(page.cleanupIds);
      await _removeCoversNoDownloadUses(page.coverArtIds);
      if (cursor == null) break;
      place = (value: cursor, startMark: response.startMark);
    }
  }

  /// The parent ids known here may be other artists and albums on a restored
  /// server, so the catalog no longer counts as reconciled.
  Future<Never> _refuseRestoredServer(
    GetChangesResponseDto response, {
    required int requestedAfter,
  }) async {
    try {
      await _binding.clearCatalogReconciled(
        _bindingToken,
        servedBy: response.servedBy,
      );
    } on BindingFencedException {
      // a reset is under way: nothing to clear
    }
    throw ServerRegressedException(
      requestedAfter: requestedAfter,
      latestRevision: response.latestRevision,
    );
  }

  /// Reconcile a single track to current server truth: refetch it and upsert
  /// locally, or delete it locally if the music server itself reports it gone.
  /// Unlike [syncChanges] this does not consult the watermark, so it can
  /// recover a track even after the watermark has advanced past the change
  /// that needs re-applying (the conflict "take server" case). Does not move
  /// the watermark — a later `/changes` pull is still authoritative.
  /// [rebuildParentFts]: false lets a caller batching several single-track
  /// refetches in a row (e.g. retrying multiple queued take-server markers)
  /// defer this to one rebuild after the whole batch instead of paying it
  /// once per track.
  Future<SyncResult> refetchAndApplyTrack(
    String uuidId, {
    bool rebuildParentFts = true,
  }) async {
    final effects = _SyncEffects();
    ClientTrackDto? dto;
    try {
      dto = await _api.getTrack(uuidId);
    } on ApiException catch (e) {
      // Gone on the server: deleted here too (dto stays null).
      if (!e.isGoneOnServer) rethrow;
    }
    await _binding.runFenced(_bindingToken, () async {
      if (dto != null) {
        await _store(dto, effects, rebuildParentFts: rebuildParentFts);
        await _db.buildOnTakenServerVersion(uuidId, dto.revision);
        return;
      }
      final before = await _readSearchBefore({uuidId}, upserted: const []);
      await _removeFromQueues([uuidId], effects);
      await _deleteTracks([uuidId], effects);
      await _updateSearchIndex(
        before,
        parentsPruned: rebuildParentFts && effects.parentRowsPruned > 0,
      );
    });
    _committed.addCommitted(effects);
    await _attemptOwnedCleanup(effects.cleanupIds);
    await _removeCoversNoDownloadUses(effects.coverArtIds);
    return SyncResult(
      affectedQueueSessionIds: effects.affectedQueueSessionIds,
      deletedTrackUuids: effects.deletedTrackUuids,
      endedQueueSessionIds: effects.endedSessionIds,
    );
  }

  /// Writes [track] as the server has it now, as a page of changes would. It
  /// takes no turn: the caller holds the edit mutex.
  Future<void> storeTrack(ClientTrackDto track) =>
      _binding.runFenced(_bindingToken, () => _store(track, _SyncEffects()));

  Future<void> _store(
    ClientTrackDto track,
    _SyncEffects effects, {
    bool rebuildParentFts = true,
  }) async {
    final before = await _readSearchBefore(
      {track.uuidId},
      upserted: [if (rebuildParentFts) track],
    );
    // A version this device has read already may spell its artist or album as
    // they were before a later change of another track.
    final isKnown = await _db.revisionOf(track.uuidId) == track.revision;
    effects.parentRowsPruned += await _upsertTracks(
      [track],
      rebuildParentFts: rebuildParentFts,
      keepsParentRows: isKnown,
    );
    await _updateSearchIndex(
      before,
      parentsPruned: rebuildParentFts && effects.parentRowsPruned > 0,
    );
    await _db.spellWaitingRenames();
  }

  /// The search state of what a write of [trackIds] changes. The artists and
  /// albums it writes are those that the [upserted] tracks carry.
  Future<SearchBeforeWrite> _readSearchBefore(
    Set<String> trackIds, {
    required Iterable<ClientTrackDto> upserted,
  }) => _db.readSearchBeforeWrite(
    trackIds: trackIds,
    artistIds: {for (final track in upserted) ?track.metadata.artistId},
    albumIds: {for (final track in upserted) ?track.metadata.albumId},
  );

  /// The search update of a page or a refetch, run in its transaction after its
  /// writes. If the index turns out not to hold what the tables say (FTS5
  /// raises SQLITE_CORRUPT_VTAB, see [isSearchIndexMismatch]), the partial
  /// update is undone (it ran in a savepoint) and the three search tables are
  /// rebuilt in full from the rows just written, so these are saved and the
  /// sync goes on. Any other error fails the write.
  Future<void> _updateSearchIndex(
    SearchBeforeWrite before, {
    required bool parentsPruned,
  }) async {
    try {
      await _db.transaction(
        () => _db.applySearchDelta(before, parentsPruned: parentsPruned),
      );
    } on Object catch (e) {
      if (!isSearchIndexMismatch(e)) rethrow;
      developer.log(
        'The search index did not match the library; rebuilt it in full',
        name: 'SyncService',
      );
      await _db.rebuildFtsIndexes();
    }
  }

  /// Applies an ordered change page, grouping consecutive runs of the same
  /// type so upserts and deletes are batched without reordering across a
  /// type boundary (preserving revision order between them). The queues lose
  /// all deleted tracks of the page first, in one step: a deleted track has
  /// left them for good, also when a later entry brings it back.
  Future<void> _applyChanges(
    List<ChangeEntryDto> changes,
    _SyncEffects effects,
  ) async {
    await _removeFromQueues([
      for (final e in changes)
        if (e.type == ChangeEntryType.delete) e.uuidId,
    ], effects);
    var i = 0;
    while (i < changes.length) {
      final type = changes[i].type;
      var j = i;
      while (j < changes.length && changes[j].type == type) {
        j++;
      }
      final run = changes.sublist(i, j);
      switch (type) {
        case ChangeEntryType.upsert:
          effects.parentRowsPruned += await _upsertTracks([
            for (final e in run) e.track!,
          ]);
        case ChangeEntryType.delete:
          await _deleteTracks([for (final e in run) e.uuidId], effects);
      }
      i = j;
    }
  }

  /// Returns how many artist and album rows the orphan prune removed. With
  /// [keepsParentRows], an artist or album that is here keeps its row.
  Future<int> _upsertTracks(
    List<ClientTrackDto> tracks, {
    bool rebuildParentFts = true,
    bool keepsParentRows = false,
  }) async {
    // A name a queued edit shows may be another album's or artist's by now.
    return _db.withRowEditsLifted(() async {
      await _db.buildOnUnansweredEdits(tracks);
      final uuids = {for (final dto in tracks) dto.uuidId};
      final leftAlbums = await _db.albumsListing(uuids);
      await _db.batch((batch) {
        // Artists first (parent table).
        for (final dto in tracks) {
          final meta = dto.metadata;
          final artistName = listedArtistName(
            albumArtist: meta.albumArtist,
            artist: meta.artist,
          );
          if (meta.artistId != null && artistName != null) {
            final artistRow = ArtistsCompanion(
              id: Value(meta.artistId!),
              name: Value(artistName),
            );
            batch.insert(
              _db.artists,
              artistRow,
              mode: keepsParentRows
                  ? InsertMode.insertOrIgnore
                  : InsertMode.insertOrReplace,
            );
          }
        }

        // Upsert albums (references artists)
        for (final dto in tracks) {
          final meta = dto.metadata;
          if (meta.albumId != null && meta.artistId != null) {
            final albumName = savedName(meta.album);
            final albumRow = AlbumsCompanion(
              id: Value(meta.albumId!),
              name: Value(albumName),
              artistId: Value(meta.artistId!),
              // Of singles; a named album gets its year below.
              year: Value(meta.year),
              isSingleGrouping: Value(albumName == null),
            );
            batch.insert(
              _db.albums,
              albumRow,
              mode: keepsParentRows
                  ? InsertMode.insertOrIgnore
                  : InsertMode.insertOrReplace,
            );
          }
        }

        // Upsert tracks and trackmetadata
        for (final dto in tracks) {
          final tracksRow = tracksCompanionFromDto(dto);
          final metaRow = trackmetadataCompanionFromDto(dto);
          batch.insert(
            _db.tracks,
            tracksRow,
            onConflict: DoUpdate((_) => tracksRow),
          );
          batch.insert(
            _db.trackmetadata,
            metaRow,
            onConflict: DoUpdate((_) => metaRow),
          );
        }
      });
      await _db.writeHighestYears({
        ...leftAlbums,
        for (final dto in tracks) ?dto.metadata.albumId,
      }, justSynced: uuids);
      await _db.showWaitingEditsAgain(uuids);
      return _pruneOrphanParents();
    }, rebuildParentFts: rebuildParentFts);
  }

  /// Returns how many artist and album rows it removed.
  Future<int> _pruneOrphanParents() async {
    // customUpdate (not customStatement) so the deletes notify the albums/
    // artists stream watchers directly — the reactive browse lists drop the
    // emptied cards without depending on a sibling write to trigger them.
    final albumsRemoved = await _db.customUpdate(
      'DELETE FROM albums WHERE NOT EXISTS ('
      'SELECT 1 FROM trackmetadata tm WHERE tm.album_id = albums.id'
      ')',
      updates: {_db.albums},
      updateKind: UpdateKind.delete,
    );
    final artistsRemoved = await _db.customUpdate(
      'DELETE FROM artists WHERE NOT EXISTS ('
      'SELECT 1 FROM trackmetadata tm WHERE tm.artist_id = artists.id'
      ')',
      updates: {_db.artists},
      updateKind: UpdateKind.delete,
    );
    return albumsRemoved + artistsRemoved;
  }

  /// Must run inside the caller's fenced transaction, before the tracks are
  /// deleted.
  Future<void> _removeFromQueues(
    List<String> uuids,
    _SyncEffects effects,
  ) async {
    final removal = await _queueRepo.removeTrackUuidsFromQueuesInTransaction(
      uuids,
    );
    effects.affectedQueueSessionIds.addAll(removal.affectedSessionIds);
    effects.land(
      ended: removal.endedSessionIds,
      relanded: removal.relandedSessionIds,
    );
  }

  /// Must run inside the caller's fenced transaction. Adds the deleted
  /// tracks' downloaded files to the durable cleanup queue (same transaction,
  /// before the references are lost) and adds the row ids to the effects'
  /// cleanup ids; the caller attempts them only after that transaction
  /// commits. It also collects the tracks' downloaded cover ids, which the
  /// caller removes after the commit where no remaining download uses them.
  Future<void> _deleteTracks(List<String> uuids, _SyncEffects effects) async {
    // Child rows go first (trackmetadata before tracks). The schema declares
    // those references, but the app never turns SQLite's foreign_keys on, so
    // nothing enforces the order (see AppDatabase).
    for (final chunk in uuids.slices(idsPerStatement)) {
      effects.deletedTrackUuids.addAll(chunk);
      await _db.transaction(() async {
        effects.cleanupIds.addAll(
          await _ownedCleanup.enqueueInTransaction(
            await _localFilePathsForTracks(chunk),
            localBindingId: _bindingToken,
          ),
        );
        if (_removeUnusedCovers != null) {
          effects.coverArtIds.addAll(await _db.downloadedCoverArtIds(chunk));
        }
        final leftAlbums = await _db.albumsListing(chunk);
        await (_db.delete(
          _db.trackmetadata,
        )..where((t) => t.uuidId.isIn(chunk))).go();
        await (_db.delete(_db.tracks)..where((t) => t.uuidId.isIn(chunk))).go();
        await _db.rejectUnsentEditsOfDeletedTracks(chunk);
        effects.parentRowsPruned += await _pruneOrphanParents();
        await _db.withRowEditsLifted(
          () => _db.writeHighestYears(leftAlbums, justSynced: const {}),
        );
      });
    }
  }

  Future<List<String>> _localFilePathsForTracks(List<String> uuids) async {
    // Includes a kept damaged copy.
    return _db.ownedTrackFilePaths(uuids: uuids);
  }

  /// Best effort after the fenced commit: the rows are durable and the
  /// cleanup runner retries them, so a failing attempt never fails the sync.
  Future<void> _attemptOwnedCleanup(List<int> ids) async {
    if (ids.isEmpty) return;
    try {
      await _ownedCleanup.cleanRows(ids, bindingToken: _bindingToken);
    } on Object catch (e) {
      developer.log(
        'owned cleanup attempt failed for ${ids.length} row(s): $e',
        name: 'SyncService',
      );
    }
  }

  /// After the fenced commit: deletes each of [ids] that no remaining
  /// download uses. Best effort: a failure keeps the covers and is logged.
  Future<void> _removeCoversNoDownloadUses(Set<int> ids) async {
    final remove = _removeUnusedCovers;
    if (remove == null || ids.isEmpty) return;
    try {
      await remove(ids, _db.coverArtUsedByDownload);
    } catch (e) {
      developer.log(
        'stored covers kept: ${e.runtimeType}',
        name: 'SyncService',
      );
    }
  }
}

/// What applying catalog changes did: the queue sessions touched, the
/// deleted tracks, the sessions whose playback must stop or may go on, and
/// the clean-up rows to attempt after the commit. A page or a refetch
/// collects into its own; the service merges it into its committed effects
/// only after the fenced transaction returned.
class _SyncEffects {
  final affectedQueueSessionIds = <int>{};
  final deletedTrackUuids = <String>{};

  /// Sessions whose removed current item was the end of the queue (no wrap).
  final endedSessionIds = <int>{};

  /// Sessions that landed on an item again after being ended.
  final relandedSessionIds = <int>{};

  final cleanupIds = <int>[];

  /// Downloaded covers of the deleted tracks, removed after the commit when
  /// unused. Not merged into the committed effects.
  final coverArtIds = <int>{};

  /// Artist and album rows the orphan prune removed: the page's parent search
  /// indexes must be rebuilt. Not merged into the committed effects.
  int parentRowsPruned = 0;

  /// The one rule for ended sessions: a session that re-landed is no longer
  /// ended; one that ended (later) is.
  void land({required Set<int> ended, required Set<int> relanded}) {
    endedSessionIds
      ..removeAll(relanded)
      ..addAll(ended);
    relandedSessionIds.addAll(relanded);
  }

  /// Merges [committed] (a page or a refetch whose transaction committed).
  void addCommitted(_SyncEffects committed) {
    affectedQueueSessionIds.addAll(committed.affectedQueueSessionIds);
    deletedTrackUuids.addAll(committed.deletedTrackUuids);
    land(
      ended: committed.endedSessionIds,
      relanded: committed.relandedSessionIds,
    );
  }
}
