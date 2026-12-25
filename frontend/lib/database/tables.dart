part of 'database.dart';

// ── Table definitions ──────────────────────────────────────────────────

// The server alone decides which names are taken. A name can be on two rows
// here between two pages of a sync: the one that gives it up and the one that
// gets it. So neither an artist's name nor an album's is unique.
class Artists extends Table {
  IntColumn get id => integer()();
  TextColumn get name => text()();
  TextColumn get nameLower => text().generatedAs(name.lower(), stored: true)();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_albums_name_lower', columns: {#nameLower})
@TableIndex(name: 'idx_albums_artist_id', columns: {#artistId})
@TableIndex.sql(
  'CREATE INDEX idx_albums_regular '
  'ON albums (name_lower, artist_id) WHERE is_single_grouping = 0',
)
class Albums extends Table {
  IntColumn get id => integer()();
  TextColumn get name => text().nullable()();
  TextColumn get nameLower =>
      text().nullable().generatedAs(name.lower(), stored: true)();
  IntColumn get artistId => integer().references(Artists, #id)();
  IntColumn get year => integer().nullable()();
  BoolColumn get isSingleGrouping =>
      boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

// Cleanup of a dropped download asks whether any track still holds the path;
// both columns are looked up by equality. The second index leaves the
// undamaged rows out: a list of usable downloads asks for `damaged_file_path IS
// NULL`, and with them in it SQLite would read that list through this index and
// sort it whole, instead of reading the index of the list's order.
@TableIndex(name: 'idx_tracks_file_path', columns: {#filePath})
@TableIndex.sql(
  'CREATE INDEX idx_tracks_damaged_file_path '
  'ON tracks (damaged_file_path) WHERE damaged_file_path IS NOT NULL',
)
@TableIndex.sql(
  'CREATE INDEX idx_tracks_added_order ON tracks (created_at DESC, uuid_id)',
)
class Tracks extends Table {
  TextColumn get uuidId => text()();
  TextColumn get filePath => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get lastUpdated => integer()();
  // Monotonic per-track revision from the server, written on every `/changes`
  // upsert. The conflict-detection base for edits (Option A). The server
  // never sends null and every write sets it, so the column is required.
  IntColumn get revision => integer()();
  // Size in bytes and bit depth of the track's file on the server, written on
  // every `/changes` upsert. Null = unknown, never 0; a lossy file has no bit
  // depth. The size of this device's download is `file_size_bytes`.
  IntColumn get masterSizeBytes => integer().nullable()();
  IntColumn get bitDepth => integer().nullable()();
  // Which file of the track the server has: it counts up with every new one,
  // so a stream can name the file its byte ranges are of. Null = unknown.
  IntColumn get fileVersion => integer().nullable()();
  // Bitrate of the file actually stored on disk. Null until a download
  // completes. May differ from trackmetadata.bitrate_kbps when downloaded at
  // a lower quality than the server source (e.g. 128 kbps download from a
  // 320 kbps source) or when bitrate passthrough serves the original.
  IntColumn get downloadedBitrateKbps => integer().nullable()();
  IntColumn get fileSizeBytes => integer().nullable()();
  // The quality preset the user/server selected for this download (e.g.
  // 'original', '320'). Independent of `downloadedBitrateKbps`, which is the
  // bitrate actually written to disk. Storing both lets us answer
  // "is the file at the requested quality?" idempotently even when the
  // backend served a passthrough that didn't match the requested bitrate.
  TextColumn get downloadedQuality => text().nullable()();
  // The server revision the downloaded bytes are current as of. Compared
  // against the live `revision` to detect a stale download (the track changed
  // server-side since -- audio, tags or artwork -- but the local file is
  // untouched). Stamped from the stream response's `X-Track-Revision` header;
  // older servers don't send it, so the fallback is the local revision read
  // BEFORE the request (erring early: a harmless false-positive stale beats
  // recording an old-master file as fresh forever), and 0 when even that is
  // unknown so any later revision flags it. Null when no download is
  // recorded (never flagged -- nothing to compare to).
  // Advanced in step with the user's OWN successful edits (see
  // [AppDatabase.recordOwnEditRevision]): the app shows metadata from this DB,
  // not the file's tags, so a self-edit doesn't make the copy outdated.
  IntColumn get downloadedAtRevision => integer().nullable()();
  // The codec actually written to disk. Read off the stream response's
  // `X-Audio-Codec` header (the server passes a lossy source through unchanged
  // when its bitrate is already <= the requested preset, so a non-original
  // download is NOT always AAC). See `TrackDownloader.resolveDownloadedCodec`
  // for the fallback used against servers that don't send it.
  TextColumn get downloadedCodec => text().nullable()();
  // Re-arms (not a bool) when `revision` climbs again after a dismiss, so a
  // SECOND server-side change re-surfaces the stale warning even if the
  // first one was dismissed.
  IntColumn get staleDismissedAtRevision => integer().nullable()();

  /// The person's own last saved edits led the track on the server from this
  /// version to [ownEditsTo], with no change by another device in between. Null
  /// before the first one.
  IntColumn get ownEditsFrom => integer().nullable()();
  IntColumn get ownEditsTo => integer().nullable()();
  // The download at this path failed to play although the device can play
  // audio (damaged; marked only with evidence). It is the
  // path in `file_path`, which is kept with the other download columns, so a
  // re-download knows the original quality and Delete knows the file. Every
  // "usable download" rule ([usableDownloadPredicate]) excludes it: online
  // the track streams, offline it is skipped. The file is never deleted
  // automatically; a re-download or the user's Delete removes it. Null = not
  // damaged. (An older store may hold a damaged path with `file_path`
  // cleared; cleanup reads both columns.)
  TextColumn get damagedFilePath => text().nullable()();

  @override
  Set<Column> get primaryKey => {uuidId};
}

@TableIndex(name: 'idx_title', columns: {#title})
@TableIndex(name: 'idx_artist', columns: {#artist})
@TableIndex(name: 'idx_album', columns: {#album})
@TableIndex(name: 'idx_album_artist', columns: {#albumArtist})
@TableIndex(name: 'idx_tm_artist_id', columns: {#artistId})
@TableIndex(name: 'idx_tm_album_id', columns: {#albumId})
@TableIndex(name: 'idx_year', columns: {#year})
@TableIndex(name: 'idx_date', columns: {#date})
@TableIndex(name: 'idx_genre', columns: {#genre})
// NOCASE companion to idx_genre (which is BINARY) so the autocomplete prefix
// scan `genre LIKE ?` stays index-backed and case-insensitive.
@TableIndex.sql(
  'CREATE INDEX idx_genre_nocase ON trackmetadata (genre COLLATE NOCASE)',
)
@TableIndex(name: 'idx_track_number', columns: {#trackNumber})
@TableIndex(name: 'idx_disc_number', columns: {#discNumber})
@TableIndex(name: 'idx_codec', columns: {#codec})
@TableIndex(name: 'idx_duration', columns: {#duration})
@TableIndex(name: 'idx_bitrate_kbps', columns: {#bitrateKbps})
@TableIndex(name: 'idx_sample_rate_hz', columns: {#sampleRateHz})
@TableIndex(name: 'idx_channels', columns: {#channels})
@TableIndex(name: 'idx_has_album_art', columns: {#hasAlbumArt})
// This index and the next serve only an ORDER BY of these same expressions, as
// [_trackOrderClause] writes them for the whole library and for the titles: a
// change of either is one of both.
@TableIndex.sql(
  'CREATE INDEX idx_tm_library_queue_order ON trackmetadata ('
  'artist IS NULL, '
  "CASE WHEN artist LIKE 'the _%' THEN substr(artist, 5) ELSE artist END "
  'COLLATE NOCASE, '
  'artist_id, '
  'album IS NULL, '
  "CASE WHEN album LIKE 'the _%' THEN substr(album, 5) ELSE album END "
  'COLLATE NOCASE, '
  'CASE WHEN album IS NOT NULL THEN album_id END, '
  'disc_number, track_number, uuid_id)',
)
@TableIndex.sql(
  'CREATE INDEX idx_tm_title_order ON trackmetadata ('
  'title IS NULL, title COLLATE NOCASE, uuid_id)',
)
@TableIndex.sql(
  'CREATE INDEX idx_tm_artist_queue_order '
  'ON trackmetadata (artist_id, album, disc_number, track_number, uuid_id)',
)
@TableIndex.sql(
  'CREATE INDEX idx_tm_album_queue_order '
  'ON trackmetadata (artist_id, album_id, disc_number, track_number, uuid_id)',
)
class Trackmetadata extends Table {
  TextColumn get uuidId => text().references(Tracks, #uuidId)();
  TextColumn get title => text().nullable()();
  TextColumn get artist => text().nullable()();
  TextColumn get album => text().nullable()();
  TextColumn get albumArtist => text().nullable()();
  IntColumn get artistId => integer().nullable().references(Artists, #id)();
  IntColumn get albumId => integer().nullable().references(Albums, #id)();
  IntColumn get year => integer().nullable()();
  TextColumn get date => text().nullable()();
  TextColumn get genre => text().nullable()();
  IntColumn get trackNumber => integer().nullable()();
  IntColumn get discNumber => integer().nullable()();
  TextColumn get codec => text().nullable()();
  // Audio properties: null = unknown (the server couldn't determine it); 0
  // is a real value, never a stand-in for unknown.
  RealColumn get duration => real().nullable()();
  RealColumn get bitrateKbps => real().nullable()();
  IntColumn get sampleRateHz => integer().nullable()();
  IntColumn get channels => integer().nullable()();
  BoolColumn get hasAlbumArt => boolean().withDefault(const Constant(false))();
  IntColumn get coverArtId => integer().nullable()();

  @override
  Set<Column> get primaryKey => {uuidId};
}

class QueueSessions extends Table {
  IntColumn get id => integer().autoIncrement()();
  BoolColumn get isActive => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  TextColumn get sourceType => text()(); // library|artist|album|search|single
  IntColumn get sourceArtistId => integer().nullable()();
  IntColumn get sourceAlbumId => integer().nullable()();
  IntColumn get currentItemId => integer().nullable()();
  IntColumn get currentPositionMs => integer().withDefault(const Constant(0))();
  TextColumn get repeatMode => text().withDefault(const Constant('off'))();
  BoolColumn get shuffleEnabled =>
      boolean().withDefault(const Constant(false))();
}

@TableIndex(
  name: 'idx_queue_session_items_session_position',
  columns: {#sessionId, #queueType, #position},
)
@TableIndex(
  name: 'idx_queue_session_items_session_uuid',
  columns: {#sessionId, #uuidId},
)
class QueueSessionItems extends Table {
  IntColumn get itemId => integer().autoIncrement()();
  IntColumn get sessionId =>
      integer().references(QueueSessions, #id, onDelete: KeyAction.cascade)();
  TextColumn get queueType => text().withDefault(const Constant('main'))();
  IntColumn get position => integer()();
  TextColumn get uuidId => text().references(Tracks, #uuidId)();

  @override
  List<String> get customConstraints => const [
    'UNIQUE(session_id, queue_type, position)',
  ];
}

@TableIndex(
  name: 'idx_queue_session_play_order_session_position',
  columns: {#sessionId, #playPosition},
)
@TableIndex(
  name: 'idx_queue_session_play_order_session_item',
  columns: {#sessionId, #itemId},
)
class QueueSessionPlayOrder extends Table {
  IntColumn get sessionId =>
      integer().references(QueueSessions, #id, onDelete: KeyAction.cascade)();
  IntColumn get playPosition => integer()();
  IntColumn get itemId => integer().references(
    QueueSessionItems,
    #itemId,
    onDelete: KeyAction.cascade,
  )();

  @override
  Set<Column> get primaryKey => {sessionId, playPosition};

  @override
  List<String> get customConstraints => const ['UNIQUE(session_id, item_id)'];
}

/// Outbox of unflushed metadata edits, in the order they were made: an edit of
/// one track ([uuidId]), or one edit of every track of an album or an artist
/// ([batchId], its tracks in [PendingBatchTracks]).
@TableIndex(name: 'idx_pending_edits_uuid', columns: {#uuidId})
class PendingEdits extends Table {
  /// The entry's place in the order. An edit that joins a waiting entry takes
  /// that entry's place, and the edit a track gets when it leaves a batch the
  /// first one, below 1.
  IntColumn get id => integer().autoIncrement()();

  /// The edited track; null for a batch.
  TextColumn get uuidId => text().nullable()();

  /// Made on this device: the name the server knows the batch by, so a resend
  /// is recognised.
  TextColumn get batchId => text().nullable().unique()();

  /// The album a batch edits; null for an artist's batch.
  IntColumn get albumId => integer().nullable()();

  /// The artist a batch edits, or the artist of its album.
  IntColumn get artistId => integer().nullable()();

  /// The name a batch gives its artist; null for any other edit.
  TextColumn get newArtistName => text().nullable()();

  /// With [newArtistName]: the artist who has that name already and with whom
  /// the person agreed to merge; null for a plain rename.
  IntColumn get agreedMergeArtistId => integer().nullable()();

  /// While a `conflicted` rename asks whether to merge with another artist:
  /// that artist. [rejectionReason] is the question.
  IntColumn get askedMergeArtistId => integer().nullable()();

  /// The coalesced value-map as JSON: keys present = touched, a `null` value =
  /// an explicit clear (so "cleared" is distinct from "untouched"). Empty for
  /// the rename of an artist.
  TextColumn get valuesJson => text()();

  /// `db_only` or `db_and_master` — monotonically escalates, never downgrades.
  TextColumn get writeMode => text()();

  /// The track revision this edit builds on: the one the person saw, or the
  /// newest that their own earlier edits have made since. Nullable = "unknown
  /// base" → forces the conflict path on flush. A batch has one per track
  /// ([PendingBatchTracks.baseRevision]).
  IntColumn get baseRevision => integer().nullable()();

  /// `pending` (awaiting flush), `conflicted` (the person has to answer: the
  /// server has newer versions, or a rename would merge two artists),
  /// `rejected` (permanently refused: a 422 or the track is gone; shown with
  /// [rejectionReason] until dismissed), `take_server` (resolution chosen;
  /// the authoritative single-track refetch hasn't succeeded yet — retried
  /// after each sync), or `sent` (a batch the server accepted and saves in the
  /// background: its result is asked for, and it is not sent again).
  TextColumn get status => text().withDefault(const Constant('pending'))();

  /// The server's current revision, recorded on a 409 so a "keep mine"
  /// resolution can rebase onto it. A batch has one per track
  /// ([PendingBatchTracks.serverRevision]).
  IntColumn get serverRevision => integer().nullable()();

  /// The track's editable columns without this edit (JSON): as they were at the
  /// first edit joined here, or as a sync brought them since. Lets "take
  /// server"/discard revert the optimistic local write without a network
  /// round-trip. For a batch: the `album`, `artist` and `year` of the album's
  /// or artist's own row before the edit, and while a merge of two artists
  /// shows, all that it moved (`merged`).
  TextColumn get originalValuesJson => text().nullable()();

  /// The sentence shown with the edit in the pending-edits banner: why it was
  /// rejected, until dismissed, what a pending one waits for, or what one in
  /// conflict asks.
  TextColumn get rejectionReason => text().nullable()();

  /// True from the moment an edit is sent until an answer shows whether it was
  /// saved, also when the answer was lost. Its request stays as it was sent for
  /// that long: a new edit of the track does not join it.
  BoolColumn get sent => boolean().withDefault(const Constant(false))();

  /// True while this batch shows on the library's rows of its album or artist,
  /// beside the tags of its tracks.
  BoolColumn get onOwnRow => boolean().withDefault(const Constant(false))();

  IntColumn get updatedAt => integer()();

  @override
  List<String> get customConstraints => const [
    'CHECK ((uuid_id IS NULL) = (batch_id IS NOT NULL))',
    'CHECK ((batch_id IS NULL) = (artist_id IS NULL))',
    'CHECK (album_id IS NULL OR batch_id IS NOT NULL)',
    'CHECK (new_artist_name IS NULL OR '
        '(batch_id IS NOT NULL AND album_id IS NULL))',
    'CHECK (new_artist_name IS NOT NULL OR '
        '(agreed_merge_artist_id IS NULL AND asked_merge_artist_id IS NULL))',
  ];
}

/// The tracks of a batch in [PendingEdits]. Deleted with it by the code that
/// deletes it (see [AppDatabase]).
@TableIndex(name: 'idx_pending_batch_tracks_uuid', columns: {#uuidId})
class PendingBatchTracks extends Table {
  IntColumn get editId =>
      integer().references(PendingEdits, #id, onDelete: KeyAction.cascade)();
  TextColumn get uuidId => text()();

  /// The revision the edit builds on; null = unknown.
  IntColumn get baseRevision => integer().nullable()();

  /// The server's current revision of the track, when the last answer named it
  /// in a conflict.
  IntColumn get serverRevision => integer().nullable()();

  /// The track's editable columns before the edit (JSON); null for a track the
  /// batch was not made with and this device does not show the edit on.
  TextColumn get originalValuesJson => text().nullable()();

  /// What the batch writes on this track (JSON) where that differs from track
  /// to track, as in the rename of an artist; null: the values of the entry.
  TextColumn get valuesJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {editId, uuidId};
}

/// The server this database's catalog belongs to. Holds exactly one row
/// whenever a session URL exists; [id] is pinned to 1 so a second row can
/// never be inserted.
class ServerBinding extends Table {
  IntColumn get id =>
      // Reason: drift_dev reads the CHECK statically; the getter never runs.
      // ignore: recursive_getters
      integer().withDefault(const Constant(1)).check(id.equals(1))();

  /// The server's persistent instance id. The sign-in, the row's one writer,
  /// always stores it; null would mean unknown, never "any server".
  TextColumn get instanceId => text().nullable()();

  /// Random UUID minted when the row is created.
  TextColumn get localBindingId => text()();
  TextColumn get lastBaseUrl => text()();

  /// UTC milliseconds since epoch.
  IntColumn get boundAt => integer()();
  BoolColumn get catalogReconciledAtBinding =>
      boolean().withDefault(const Constant(false))();

  /// The bound user's server id. NULL = unknown user, so the next login
  /// resets (unknown is never 0).
  IntColumn get userId => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Per-stream sync cursors, e.g. the catalog `/changes` cursor.
class SyncCursors extends Table {
  TextColumn get stream => text()();
  IntColumn get value => integer()();

  /// The server's start mark that came with the page read up to [value]. NULL
  /// = that answer carried none.
  TextColumn get startMark => text().nullable()();

  @override
  Set<Column> get primaryKey => {stream};
}

@TableIndex(
  name: 'idx_history_events_pending',
  columns: {#pendingUpload, #localId},
)
@TableIndex.sql(
  'CREATE INDEX idx_history_events_kind_occurred '
  'ON history_events (kind, occurred_at DESC, event_uuid DESC)',
)
class HistoryEvents extends Table {
  IntColumn get localId => integer().autoIncrement()();
  TextColumn get eventUuid => text().unique()();
  TextColumn get kind => text()();
  TextColumn get entityType => text()();
  TextColumn get entityRef => text()();
  IntColumn get occurredAt => integer()();
  RealColumn get secondsPlayed => real().nullable()();
  RealColumn get trackLength => real().nullable()();
  IntColumn get serverRevision => integer().nullable().unique()();
  IntColumn get receivedAt => integer().nullable()();
  BoolColumn get pendingUpload => boolean()();
}

class LocalCounters extends Table {
  TextColumn get key => text()();
  IntColumn get value => integer()();

  @override
  Set<Column> get primaryKey => {key};
}

class HistorySyncFailures extends Table {
  TextColumn get eventUuid => text()();
  TextColumn get reason => text()();
  TextColumn get detail => text().nullable()();
  IntColumn get failedAt => integer()();

  @override
  Set<Column> get primaryKey => {eventUuid};
}

class HistoryConflictArchive extends Table {
  IntColumn get archiveId => integer().autoIncrement()();
  TextColumn get eventUuid => text()();
  TextColumn get payloadJson => text()();
  IntColumn get archivedAt => integer()();
}

@TableIndex.sql(
  "CREATE UNIQUE INDEX idx_active_listens_accumulating "
  "ON active_listens (state) WHERE state = 'accumulating'",
)
class ActiveListens extends Table {
  TextColumn get listenUuid => text()();
  IntColumn get queueSessionId => integer()();
  IntColumn get queueItemId => integer()();
  TextColumn get trackUuid => text()();
  IntColumn get startedAt => integer()();
  RealColumn get durationSeconds => real().nullable()();
  IntColumn get accumulatedMicros => integer()();
  IntColumn get lastCheckpointAt => integer()();
  TextColumn get state =>
      // Reason: drift_dev reads the CHECK statically; the getter never runs.
      // ignore: recursive_getters
      text().check(state.isIn(['accumulating', 'finalizing']))();
  TextColumn get finalPayloadJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {listenUuid};
}

/// Client durable-submission rows: persisted before sending so a
/// crash or ambiguous response can be resolved by operation id. A raw-stream
/// request has no frozen body (NULL `frozen_body_json`).
@TableIndex(
  name: 'idx_durable_submissions_unresolved',
  columns: {#localBindingId, #kind, #state},
)
@DataClassName('DurableSubmissionRow')
class DurableSubmissions extends Table {
  TextColumn get operationUuid => text()();
  TextColumn get kind => text()();
  TextColumn get localBindingId => text()();

  /// NULL for raw-stream requests (nothing to freeze).
  TextColumn get frozenBodyJson => text().nullable()();

  /// One of the states below. Raw constraint (not `.check`) so the fresh DDL
  /// is byte-identical to the version-1 schema snapshot's.
  TextColumn get state => text().customConstraint(
    "NOT NULL CHECK (state IN ('prepared', 'sent', 'accepted', 'rejected', "
    "'ambiguous'))",
  )();

  /// NULL until accepted.
  TextColumn get receiptJson => text().nullable()();

  /// NULL unless rejected.
  TextColumn get errorCode => text().nullable()();

  /// UTC milliseconds.
  IntColumn get createdAt => integer()();

  /// UTC milliseconds.
  IntColumn get updatedAt => integer()();

  /// Whether the end of the operation needs nothing more from the app or the
  /// person. Kept for the deletions only; false for every other kind.
  BoolColumn get endDealtWith => boolean().withDefault(const Constant(false))();

  @override
  List<String> get customConstraints => const ['PRIMARY KEY(operation_uuid)'];
}

/// Owned-file cleanup queue: app-owned local files (downloads) whose
/// DB reference was dropped, enqueued in the same transaction that dropped it
/// and deleted later by a worker.
@DataClassName('OwnedFileCleanupRow')
class OwnedFileCleanupEntries extends Table {
  @override
  String get tableName => 'owned_file_cleanup';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get path => text()();

  /// Which owned root the file lives under. Only downloads for now. Raw
  /// constraint (not `.check`) so the fresh DDL is byte-identical to the
  /// version-1 schema snapshot's.
  TextColumn get rootKind =>
      text().customConstraint("NOT NULL CHECK (root_kind IN ('downloads'))")();

  /// Bytes; NULL = unknown (never 0).
  IntColumn get size => integer().nullable()();

  /// File modification time, UTC microseconds since epoch; NULL = unknown.
  IntColumn get mtime => integer().nullable()();

  /// The binding token captured by the enqueuing task; NULL = no
  /// binding row existed.
  TextColumn get localBindingId => text().nullable()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();

  /// NULL until a delete attempt fails.
  TextColumn get lastError => text().nullable()();

  /// UTC milliseconds.
  IntColumn get createdAt => integer()();
}

/// Local upload transfer intents, one row per selected file, keyed by the
/// binding's `local_binding_id`.
@TableIndex(
  name: 'idx_upload_intents_batch',
  columns: {#localBindingId, #batchUuid, #selectionIndex},
)
@TableIndex(
  name: 'idx_upload_intents_state',
  columns: {
    #localBindingId,
    #lastState,
    #createdAt,
    #batchUuid,
    #selectionIndex,
    #itemUuid,
  },
)
@TableIndex(
  name: 'idx_upload_intents_digest',
  columns: {#localBindingId, #expectedSha256},
)
@TableIndex(
  name: 'idx_upload_intents_path',
  columns: {#localBindingId, #sourcePath},
)
@TableIndex(
  name: 'idx_upload_intents_run',
  columns: {#localBindingId, #runId, #lastState, #batchUuid},
)
@TableIndex(
  name: 'idx_upload_intents_order',
  columns: {
    #localBindingId,
    #parentItemUuid,
    #dismissed,
    #createdAt,
    #batchUuid,
    #selectionIndex,
    #itemUuid,
    #lastState,
    #lastErrorCode,
    #expectedSha256,
  },
)
class UploadIntents extends Table {
  TextColumn get itemUuid => text()();
  TextColumn get batchUuid => text()();

  /// The ZIP parent's item UUID for a server-expanded child (its review
  /// draft and operation ids live here too); NULL for a selected file.
  TextColumn get parentItemUuid => text().nullable()();
  IntColumn get selectionIndex => integer()();
  TextColumn get displayName => text()();

  /// NULL = unknown (never 0).
  TextColumn get expectedSha256 => text().nullable()();

  /// NULL = unknown (never 0).
  IntColumn get expectedLength => integer().nullable()();

  /// State vocabulary is owned by the upload pipeline, so no CHECK here.
  TextColumn get lastState => text()();
  TextColumn get lastErrorCode => text().nullable()();

  /// The current review action's operation id. The allocation's operation
  /// id is the `batch_uuid` itself (not stored here).
  TextColumn get operationUuid => text().nullable()();

  /// The local operation id of the current content transfer attempt (the
  /// PUT identity is item + digest/length); a fresh one per deliberate
  /// re-send, e.g. after the server returns the item to `allocated`.
  TextColumn get transferOperationUuid => text().nullable()();

  /// The server review version the draft and operation belong to.
  IntColumn get reviewGeneration => integer().nullable()();
  TextColumn get draftJson => text().nullable()();
  TextColumn get localBindingId => text()();

  /// UTC milliseconds.
  IntColumn get createdAt => integer()();

  /// UTC milliseconds.
  IntColumn get updatedAt => integer()();

  /// The upload run this file belongs to; NULL for an item adopted from the
  /// server's list.
  TextColumn get runId => text().nullable()();

  /// The picked file's path on this device, local only (never sent, never
  /// logged); NULL for an adopted item or when the file must be selected
  /// again.
  TextColumn get sourcePath => text().nullable()();

  /// The picked file's modification time, UTC milliseconds; NULL = unknown
  /// (a descriptor without it never matches the preparation's shortcut).
  IntColumn get sourceMtimeMs => integer().nullable()();

  /// The server's "may be retried" flag for a failed item; NULL = unknown.
  BoolColumn get lastErrorRetryable => boolean().nullable()();

  /// The person took the ended upload off this device's list. The row stays:
  /// its run counts it, and the server's list does not bring it back.
  BoolColumn get dismissed => boolean().withDefault(const Constant(false))();

  @override
  List<String> get customConstraints => const ['PRIMARY KEY(item_uuid)'];
}

/// One upload run: a folder or a file selection the person started. Counts
/// are NULL until known (never 0). Times are UTC milliseconds.
class UploadRuns extends Table {
  TextColumn get runId => text()();
  TextColumn get localBindingId => text()();

  /// Raw constraint (not `.check`) so the DDL is stable.
  TextColumn get kind =>
      text().customConstraint("NOT NULL CHECK (kind IN ('folder','files'))")();
  TextColumn get label => text()();

  /// The picked folder; NULL for a file selection. Never sent or logged.
  TextColumn get rootPath => text().nullable()();
  BoolColumn get autoImport =>
      boolean().customConstraint('NOT NULL CHECK ("auto_import" IN (0, 1))')();
  TextColumn get state => text().customConstraint(
    "NOT NULL CHECK (state IN ('preparing','needs_folder','sending',"
    "'stopped_at_limit','done','cancelled'))",
  )();
  IntColumn get filesFound => integer().nullable()();
  IntColumn get bytesFound => integer().nullable()();
  IntColumn get filesPrepared => integer().nullable()();
  IntColumn get alreadyOnServer => integer().nullable()();
  IntColumn get leftOut => integer().nullable()();
  IntColumn get notSentLimit => integer().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  List<String> get customConstraints => const ['PRIMARY KEY(run_id)'];
}

/// The digest of each file this device read for an upload, one row per
/// binding and path, local only (never sent, never logged): a file whose
/// length and modification time are unchanged is not read again, also when
/// no upload record of it is left. "Unknown" is no row.
@DataClassName('UploadDigestCacheRow')
class UploadDigestCache extends Table {
  @override
  String get tableName => 'upload_digest_cache';

  TextColumn get localBindingId => text()();
  TextColumn get sourcePath => text()();
  IntColumn get byteLength => integer()();

  /// The file's modification time, UTC milliseconds.
  IntColumn get mtimeMs => integer()();
  TextColumn get sha256 => text()();

  /// When the file was hashed, UTC milliseconds.
  IntColumn get hashedAt => integer()();

  @override
  Set<Column> get primaryKey => {localBindingId, sourcePath};
}
