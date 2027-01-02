-- The whole script is one transaction: a crash mid-init leaves no schema.
-- The user_version below must equal Database.LATEST_SCHEMA_VERSION.
-- This file is the whole schema (version 1): there is no upgrade step yet,
-- so a schema change is made here, in place.
BEGIN;

CREATE TABLE IF NOT EXISTS users (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "username" TEXT NOT NULL,
    "username_key" TEXT NOT NULL UNIQUE,
    "password_hash" TEXT NOT NULL,
    "is_admin" INTEGER NOT NULL DEFAULT 0 CHECK (is_admin IN (0,1)),
    "is_master_admin" INTEGER NOT NULL DEFAULT 0 CHECK (is_master_admin IN (0,1)),
    "library_folder" TEXT NOT NULL UNIQUE,
    "created_at" INTEGER NOT NULL,
    "disabled_at" INTEGER,
    "deleting_at" INTEGER,
    "storage_limit_kind" TEXT NOT NULL DEFAULT 'default' CHECK (storage_limit_kind IN ('default','none','bytes')),
    "storage_limit_bytes" INTEGER CHECK (storage_limit_bytes IS NULL OR storage_limit_bytes >= 1),
    CHECK ((storage_limit_kind = 'bytes') = (storage_limit_bytes IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS one_master_admin ON users(is_master_admin) WHERE is_master_admin = 1;

CREATE TABLE IF NOT EXISTS user_settings (
    "user_id" INTEGER NOT NULL REFERENCES users("id"),
    "key" TEXT NOT NULL,
    "value" TEXT NOT NULL,
    PRIMARY KEY (user_id, key)
);

CREATE TABLE IF NOT EXISTS auth_sessions (
    "token_hash" TEXT NOT NULL PRIMARY KEY,
    "media_hash" TEXT NOT NULL UNIQUE,
    "user_id" INTEGER NOT NULL REFERENCES users("id"),
    "created_at" INTEGER NOT NULL,
    "revoked_at" INTEGER
);
CREATE INDEX IF NOT EXISTS idx_auth_sessions_user ON auth_sessions(user_id);

-- Used by the offline `users delete` to remember which cover art the
-- deleted user referenced. Deliberately no FK to cover_arts, so a captured id
-- survives the art row's removal on a resumed delete.
CREATE TABLE IF NOT EXISTS user_delete_art_capture (
    "user_id" INTEGER NOT NULL REFERENCES users("id"),
    "cover_art_id" INTEGER NOT NULL,
    PRIMARY KEY ("user_id", "cover_art_id")
);

CREATE TABLE IF NOT EXISTS artists (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "name" TEXT NOT NULL,
    "name_lower" TEXT NOT NULL GENERATED ALWAYS AS (LOWER("name")) STORED,
    "owner_id" INTEGER NOT NULL REFERENCES users("id"),
    UNIQUE ("owner_id", "name_lower")
);

CREATE TABLE IF NOT EXISTS albums (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "name" TEXT,
    "name_lower" TEXT GENERATED ALWAYS AS (LOWER("name")) STORED,
    "artist_id" INTEGER NOT NULL,
    "year" INTEGER,
    "is_single_grouping" INTEGER NOT NULL DEFAULT 0 CHECK ("is_single_grouping" IN (0,1)),
    FOREIGN KEY ("artist_id") REFERENCES artists("id")
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_albums_regular
    ON albums("name_lower", "artist_id") WHERE "is_single_grouping" = 0;

CREATE UNIQUE INDEX IF NOT EXISTS idx_albums_singles
    ON albums("artist_id", COALESCE("year", -1)) WHERE "is_single_grouping" = 1;

CREATE INDEX IF NOT EXISTS idx_albums_name_lower ON albums("name_lower");
CREATE INDEX IF NOT EXISTS idx_albums_artist_id ON albums("artist_id");

CREATE TABLE IF NOT EXISTS tracks (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "uuid_id" TEXT UNIQUE NOT NULL,
    "file_path" TEXT NOT NULL,
    -- file_path in canonical caseless form (database.track_path_values: NFD,
    -- casefold, NFD), written by the same statement as every write of
    -- file_path. Two spellings a caseless disk reads as one name have one
    -- folded form.
    "file_path_fold" TEXT NOT NULL,
    -- The folder of file_path in the same form, written by the same statement.
    "file_folder_fold" TEXT NOT NULL,
    -- Size in bytes of the master file; NULL = unknown (not zero).
    file_size INTEGER CHECK (file_size IS NULL OR file_size >= 0),
    -- Bit depth of the master file; NULL = lossy, or not analysed yet.
    bits_per_sample INTEGER,
    -- Which file the master is: up by one with every new file (tags written, a
    -- conversion, a move), never with an edit of the database alone. Once more when
    -- the file of a saved tag edit came into place late, after the old one was served.
    file_version INTEGER NOT NULL DEFAULT 1,
    "created_at" INTEGER NOT NULL DEFAULT (unixepoch()),
    "last_updated" INTEGER NOT NULL DEFAULT (unixepoch()),
    -- The track's own version, assigned from revision_counter on add/update: the
    -- base an edit names and what a download is compared with.
    "revision" INTEGER NOT NULL DEFAULT 0,
    -- The change stream's watermark, from the same counter: equal to revision
    -- after an add/update, above it after a write of file_size or
    -- bits_per_sample alone.
    "change_revision" INTEGER NOT NULL DEFAULT 0,
    "owner_id" INTEGER NOT NULL REFERENCES users("id")
);

CREATE INDEX IF NOT EXISTS idx_tracks_owner_change_revision
    ON tracks("owner_id", "change_revision");
CREATE INDEX IF NOT EXISTS idx_tracks_owner_size ON tracks(owner_id, file_size);
-- No two tracks name one file (stored paths are absolute and lie in their
-- owner's library folder, so this holds across owners), and "is this path
-- taken" (Database.track_path_in_use) is one probe of this index.
CREATE UNIQUE INDEX IF NOT EXISTS idx_tracks_file_path_fold ON tracks("file_path_fold");
-- The tracks directly in one folder (Database.track_identities_in_folder, the
-- import's name choice) are one probe of this index: only those rows are read,
-- not the folders below it.
CREATE INDEX IF NOT EXISTS idx_tracks_file_folder_fold ON tracks("file_folder_fold");
-- The parent key of trackmetadata's composite FK, which makes its track_id and
-- uuid_id name the same track.
CREATE UNIQUE INDEX IF NOT EXISTS idx_tracks_id_uuid ON tracks("id", "uuid_id");

CREATE TABLE IF NOT EXISTS cover_arts (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "sha256" TEXT UNIQUE NOT NULL,
    "phash" TEXT NOT NULL,
    "phash_prefix" TEXT NOT NULL,
    "file_path" TEXT UNIQUE NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_cover_arts_phash_prefix ON cover_arts("phash_prefix");

CREATE TABLE IF NOT EXISTS trackmetadata (
    "track_id" INTEGER UNIQUE NOT NULL,
    "uuid_id" TEXT UNIQUE NOT NULL,
    "title" TEXT,
    "artist" TEXT,
    "album" TEXT,
    "album_artist" TEXT,
    "artist_id" INTEGER,
    "album_id" INTEGER,
    "year" INTEGER,
    "date" TEXT,
    "genre" TEXT,
    "track_number" INTEGER,
    "disc_number" INTEGER,
    "codec" TEXT,
    "duration" FLOAT,
    "bitrate_kbps" FLOAT,
    "sample_rate_hz" INTEGER,
    "channels" INTEGER,
    "has_album_art" INTEGER NOT NULL CHECK ("has_album_art" IN (0,1)),
    "cover_art_id" INTEGER,
    -- Set only when the art was read and proved unusable, never when a tool failed.
    "cover_art_unusable" INTEGER NOT NULL DEFAULT 0 CHECK (cover_art_unusable IN (0,1)),
    FOREIGN KEY ("track_id") REFERENCES tracks("id"),
    FOREIGN KEY ("uuid_id") REFERENCES tracks("uuid_id"),
    FOREIGN KEY ("track_id", "uuid_id") REFERENCES tracks("id", "uuid_id"),
    FOREIGN KEY ("artist_id") REFERENCES artists("id"),
    FOREIGN KEY ("album_id") REFERENCES albums("id"),
    FOREIGN KEY ("cover_art_id") REFERENCES cover_arts("id") ON DELETE SET NULL,
    CHECK (cover_art_unusable = 0 OR cover_art_id IS NULL)
);

CREATE INDEX IF NOT EXISTS idx_tm_artist_id ON trackmetadata("artist_id");
CREATE INDEX IF NOT EXISTS idx_tm_album_id ON trackmetadata("album_id");
CREATE INDEX IF NOT EXISTS idx_tm_cover_art_id ON trackmetadata("cover_art_id");
-- The cover-art backfill's read (cover_art.get_tracks_missing_cover_art): only the tracks still waiting.
CREATE INDEX IF NOT EXISTS idx_tm_art_missing ON trackmetadata(has_album_art, cover_art_unusable, cover_art_id)
  WHERE has_album_art = 1 AND cover_art_id IS NULL AND cover_art_unusable = 0;

CREATE VIRTUAL TABLE IF NOT EXISTS fts_tracks USING fts5(
    title, artist_name, album_name,
    content='', content_rowid='id', tokenize='unicode61'
);

CREATE VIRTUAL TABLE IF NOT EXISTS fts_artists USING fts5(
    name,
    content='', content_rowid='id', tokenize='unicode61'
);

CREATE VIRTUAL TABLE IF NOT EXISTS fts_albums USING fts5(
    name, artist_name,
    content='', content_rowid='id', tokenize='unicode61'
);

CREATE TABLE IF NOT EXISTS app_settings (
    key   TEXT NOT NULL PRIMARY KEY,
    value TEXT NOT NULL
);

-- One random mark for each start of the server, never deleted. A client sends back
-- the mark that came with the last changes it read: a database without it is an
-- older copy that was put back.
CREATE TABLE IF NOT EXISTS start_marks (
    "id"   INTEGER PRIMARY KEY,
    "mark" TEXT NOT NULL UNIQUE
);

-- Tombstones for tracks deleted from the server. The frontend's incremental
-- sync only sees rows currently in `tracks`/`trackmetadata` (hard deletes leave
-- no trace), so without a record of removed uuids the client cannot tell that
-- something disappeared and stale rows linger until a full local reset.
CREATE TABLE IF NOT EXISTS track_tombstones (
    "uuid_id"    TEXT PRIMARY KEY,
    "deleted_at" INTEGER NOT NULL,
    -- Monotonic sync watermark, assigned from revision_counter on delete.
    "revision"   INTEGER NOT NULL DEFAULT 0,
    "owner_id"   INTEGER NOT NULL REFERENCES users("id")
);

CREATE INDEX IF NOT EXISTS idx_track_tombstones_owner_revision
    ON track_tombstones("owner_id", "revision");

-- Single-row monotonic counter (id pinned to 0). Every add/update/delete, and
-- every write of a file's size or bit depth alone, allocates the next value
-- inside its write transaction, giving incremental sync a gap-free,
-- clock-independent ordering for tracks and tombstones.
CREATE TABLE IF NOT EXISTS revision_counter (
    "id"    INTEGER PRIMARY KEY CHECK ("id" = 0),
    "value" INTEGER NOT NULL
);

INSERT OR IGNORE INTO revision_counter ("id", "value") VALUES (0, 0);

-- Crash-safety journal for master-file edits and imports. A row is written *before*
-- the filesystem step (a relocate or import move, or an in-place tag overwrite)
-- so a crash in the move<->commit window is finished or reverted by an
-- idempotent reconcile pass at startup. `intent` dispatches the recovery;
-- master-type conversion uses an "intent='convert'" row in this same table.
-- Ids are never reused: a row's "(recovered <id>)" file name carries its id.
CREATE TABLE IF NOT EXISTS edit_journal (
    "id"         INTEGER PRIMARY KEY AUTOINCREMENT,
    "intent"     TEXT NOT NULL CHECK (intent IN ('relocate','inplace','convert')),
    "uuid_id"    TEXT NOT NULL,
    "old_path"   TEXT,
    "new_path"   TEXT,
    "temp_path"  TEXT,
    "conversion_job_id" INTEGER, -- the job that wrote the staged file; NULL for a tag edit's
    "created_at" INTEGER NOT NULL,
    "owner_id"   INTEGER NOT NULL REFERENCES users("id")
);
-- "Has this track a row?" is asked once per track by the audio identity queue, and a large batch edit leaves a
-- row for each of its tracks until their files are swapped in.
CREATE INDEX IF NOT EXISTS idx_edit_journal_track ON edit_journal(uuid_id);

-- Durable master-type conversion jobs. `status` is one of
-- queued/running/done/failed/cancelled; the actual FS/DB commit for a
-- conversion is guarded by an "intent='convert'" edit_journal row, not this
-- table -- this table is job lifecycle/visibility, not crash-safety.
-- `batch_id` is a nullable hook for a future bulk-conversion feature.
CREATE TABLE IF NOT EXISTS conversion_jobs (
    "id"               INTEGER PRIMARY KEY AUTOINCREMENT,
    "uuid_id"          TEXT NOT NULL,
    "target_codec"     TEXT NOT NULL,
    "target_container" TEXT NOT NULL,
    "target_bitrate"   INTEGER,
    "status"           TEXT NOT NULL DEFAULT 'queued'
                       CHECK ("status" IN ('queued','running','done','failed','cancelled')),
    "error_text"       TEXT,
    "retryable"        INTEGER CHECK ("retryable" IN (0, 1)), -- failed jobs: 1 when trying again can help, 0 when it cannot; NULL = unknown or not failed
    "batch_id"         TEXT, -- TODO(bulk-jobs): set by a future bulk enqueue
    "created_at"       INTEGER NOT NULL DEFAULT (unixepoch()),
    "updated_at"       INTEGER NOT NULL DEFAULT (unixepoch()),
    "base_revision"    INTEGER,
    "owner_id"         INTEGER NOT NULL REFERENCES users("id")
);

CREATE INDEX IF NOT EXISTS idx_conversion_jobs_uuid ON conversion_jobs("uuid_id");
CREATE INDEX IF NOT EXISTS idx_conversion_jobs_status ON conversion_jobs("status");
CREATE INDEX IF NOT EXISTS idx_conversion_jobs_owner_id ON conversion_jobs("owner_id", "id");
-- One queued or running job per track. insert_conversion_job checks the same
-- inside its own transaction; the index holds for every writer.
CREATE UNIQUE INDEX IF NOT EXISTS idx_conversion_jobs_one_active
    ON conversion_jobs("uuid_id") WHERE "status" IN ('queued','running');
CREATE INDEX IF NOT EXISTS idx_conversion_jobs_queue ON conversion_jobs(owner_id, id) WHERE status = 'queued';

-- batch_edit_jobs: the batch edits accepted to run in the background, those of one owner in the order of their ids
-- and one at a time. A row goes when its batch is saved, in the save's own transaction; the operation receipt holds
-- the result from then on. A refused batch has no receipt: its row keeps the HTTP error (status_code and detail as
-- JSON) until the batch id is sent again.
CREATE TABLE IF NOT EXISTS batch_edit_jobs (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  owner_id         INTEGER NOT NULL REFERENCES users(id),
  batch_id         TEXT NOT NULL,
  request_hash     TEXT NOT NULL,
  request          TEXT,
  writes_files     INTEGER NOT NULL CHECK (writes_files IN (0,1)),
  track_count      INTEGER NOT NULL,
  tracks_prepared  INTEGER NOT NULL DEFAULT 0,
  status           TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting','running','refused')),
  refusal          TEXT,
  lease_boot_id    TEXT,
  cancel_requested INTEGER NOT NULL DEFAULT 0 CHECK (cancel_requested IN (0,1)),
  UNIQUE (owner_id, batch_id),
  CHECK ((status = 'refused') = (refusal IS NOT NULL)),
  CHECK ((status = 'refused') = (request IS NULL))
);
CREATE INDEX IF NOT EXISTS idx_batch_edit_jobs_unended ON batch_edit_jobs(owner_id, id) WHERE status <> 'refused';

CREATE TABLE IF NOT EXISTS history_events (
    "event_uuid" TEXT NOT NULL PRIMARY KEY,
    "revision" INTEGER NOT NULL UNIQUE CHECK (revision > 0),
    "kind" TEXT NOT NULL CHECK (length(kind) BETWEEN 1 AND 64),
    "entity_type" TEXT NOT NULL CHECK (length(entity_type) BETWEEN 1 AND 64),
    "entity_ref" TEXT NOT NULL CHECK (length(entity_ref) BETWEEN 1 AND 256),
    "occurred_at" INTEGER NOT NULL CHECK (occurred_at BETWEEN 0 AND 253402300799999),
    "seconds_played" REAL CHECK (seconds_played IS NULL OR seconds_played >= 0),
    "track_length" REAL CHECK (track_length IS NULL OR track_length > 0),
    "received_at" INTEGER NOT NULL,
    "owner_id" INTEGER NOT NULL REFERENCES users("id")
);

CREATE INDEX IF NOT EXISTS idx_history_events_owner_revision
    ON history_events("owner_id", "revision");

CREATE TABLE IF NOT EXISTS history_hook_failures (
    "id" INTEGER PRIMARY KEY,
    "subscriber" TEXT NOT NULL,
    "event_uuid" TEXT NOT NULL,
    "error" TEXT NOT NULL,
    "created_at" INTEGER NOT NULL
);

-- Audio identity: one row per track.
CREATE TABLE IF NOT EXISTS track_audio_identity (
  uuid_id         TEXT PRIMARY KEY REFERENCES tracks(uuid_id) ON DELETE CASCADE,
  generation      INTEGER NOT NULL DEFAULT 0,
  exact_state     TEXT NOT NULL CHECK (exact_state IN ('pending','current','failed','unsupported')),
  exact_kind      TEXT CHECK (exact_kind IN ('pcm_sha256','pcm_float_sha256','packets_sha256')),
  exact_digest    TEXT,
  sample_rate_hz  INTEGER, channels INTEGER, bits_per_sample INTEGER,
  fp_state        TEXT NOT NULL CHECK (fp_state IN
                    ('pending','current','unavailable','too_short','low_information','failed')),
  fp_algorithm    TEXT,
  match_state     TEXT NOT NULL DEFAULT 'pending' CHECK (match_state IN ('pending','current')),
  matcher_version TEXT,
  failure_reason  TEXT,
  attempts        INTEGER NOT NULL DEFAULT 0,
  next_attempt_at INTEGER,
  priority        INTEGER NOT NULL DEFAULT 1,
  computed_at     INTEGER,
  tool_versions   TEXT
);
CREATE INDEX IF NOT EXISTS idx_tai_exact ON track_audio_identity(exact_kind, exact_digest)
  WHERE exact_digest IS NOT NULL AND exact_state IN ('current','pending');
CREATE INDEX IF NOT EXISTS idx_tai_work  ON track_audio_identity(priority, next_attempt_at)
  WHERE exact_state = 'pending' OR fp_state = 'pending' OR match_state = 'pending';
-- The next hash, found without reading the rows that wait only for their print or their comparison.
CREATE INDEX IF NOT EXISTS idx_tai_exact_work ON track_audio_identity(priority, next_attempt_at)
  WHERE exact_state = 'pending';

-- Separate table: ~3.8 KB blobs stay out of identity scans.
-- data = raw little-endian uint32 items, first 120 s.
CREATE TABLE IF NOT EXISTS track_audio_fingerprint (
  uuid_id     TEXT PRIMARY KEY REFERENCES track_audio_identity(uuid_id) ON DELETE CASCADE,
  backend     TEXT NOT NULL, algorithm TEXT NOT NULL,
  duration_s  REAL NOT NULL CHECK (duration_s > 0), item_count INTEGER NOT NULL,
  data        BLOB NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_taf_duration ON track_audio_fingerprint(duration_s);

-- The composite FKs below need a UNIQUE parent key, so this index comes first.
CREATE UNIQUE INDEX IF NOT EXISTS idx_tracks_uuid_owner ON tracks(uuid_id, owner_id);

-- Files the owner has already uploaded, by content; a row goes with its track.
-- Written after idx_tracks_uuid_owner, which its foreign key needs.
CREATE TABLE IF NOT EXISTS uploaded_files (
  owner_id    INTEGER NOT NULL REFERENCES users(id),
  sha256      TEXT NOT NULL CHECK (length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
  byte_length INTEGER NOT NULL CHECK (byte_length > 0),
  track_uuid  TEXT NOT NULL,
  recorded_at INTEGER NOT NULL,
  PRIMARY KEY (owner_id, sha256, byte_length),
  FOREIGN KEY (track_uuid, owner_id) REFERENCES tracks(uuid_id, owner_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_uploaded_files_track ON uploaded_files(owner_id, track_uuid);

-- band_rank: 0 exact / 1 strong / 2 possible. sort_score is 1.0 for exact and never NULL (keyset-safe).
-- The composite FKs back the per-owner rule: both partners are that owner's tracks.
CREATE TABLE IF NOT EXISTS track_duplicate_candidates (
  owner_id   INTEGER NOT NULL REFERENCES users(id),
  uuid_a     TEXT NOT NULL,
  uuid_b     TEXT NOT NULL,
  kind       TEXT NOT NULL CHECK (kind IN ('exact','fingerprint')),
  band_rank  INTEGER NOT NULL CHECK (band_rank IN (0,1,2)),
  sort_score REAL NOT NULL,
  matcher_version TEXT NOT NULL,
  detected_at INTEGER NOT NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','dismissed')),
  status_changed_at INTEGER,
  PRIMARY KEY (uuid_a, uuid_b),
  CHECK (uuid_a < uuid_b),
  FOREIGN KEY (uuid_a, owner_id) REFERENCES tracks(uuid_id, owner_id) ON DELETE CASCADE,
  FOREIGN KEY (uuid_b, owner_id) REFERENCES tracks(uuid_id, owner_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_tdc_b    ON track_duplicate_candidates(uuid_b);
-- idx_tdc_list serves the per-owner keyset list of possible duplicates.
CREATE INDEX IF NOT EXISTS idx_tdc_list ON track_duplicate_candidates(owner_id, status, band_rank, sort_score DESC, uuid_a, uuid_b);

-- Upload tables. Client uuids are unique per owner only;
-- a batch's status is derived from its items, never stored.
CREATE TABLE IF NOT EXISTS upload_batches (
  owner_id   INTEGER NOT NULL REFERENCES users(id),
  batch_uuid TEXT NOT NULL,
  label      TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  auto_import INTEGER NOT NULL DEFAULT 0 CHECK (auto_import IN (0,1)),
  PRIMARY KEY (owner_id, batch_uuid)
);
CREATE INDEX IF NOT EXISTS idx_upload_batches_list ON upload_batches(owner_id, created_at, batch_uuid);
-- idx_upload_batches_updated serves the janitor's retention list across owners (ANY_OWNER by design).
CREATE INDEX IF NOT EXISTS idx_upload_batches_updated ON upload_batches(updated_at, owner_id, batch_uuid);

-- upload_items: one row per client file or ZIP member. ZIP children name
-- their member and never nest; terminal receipts carry the track.
CREATE TABLE IF NOT EXISTS upload_items (
  owner_id             INTEGER NOT NULL REFERENCES users(id),
  item_uuid            TEXT NOT NULL,
  batch_uuid           TEXT NOT NULL,
  parent_item_uuid     TEXT,
  kind                 TEXT CHECK (kind IN ('audio','zip')),
  filename             TEXT NOT NULL,
  selection_index      INTEGER NOT NULL CHECK (selection_index >= 0),
  member_order_key     TEXT NOT NULL DEFAULT '',
  expected_bytes       INTEGER CHECK (expected_bytes >= 0),
  expected_sha256      TEXT CHECK (length(expected_sha256) = 64 AND expected_sha256 NOT GLOB '*[^0-9a-f]*'),
  received_bytes       INTEGER NOT NULL DEFAULT 0 CHECK (received_bytes >= 0),
  received_sha256      TEXT CHECK (length(received_sha256) = 64 AND received_sha256 NOT GLOB '*[^0-9a-f]*'),
  part_path            TEXT,
  source_path          TEXT,
  detected_metadata    TEXT,
  review_version       INTEGER NOT NULL DEFAULT 0 CHECK (review_version >= 0),
  state                TEXT NOT NULL CHECK (state IN ('allocated','receiving','validating','review_ready','committing','imported','duplicate','expanded','failed','duplicate_conflict','expired','cancelled')),
  error_code           TEXT,
  error_message        TEXT,
  error_retryable      INTEGER CHECK (error_retryable IN (0,1)),
  cancel_requested     INTEGER NOT NULL DEFAULT 0 CHECK (cancel_requested IN (0,1)),
  lease_boot_id        TEXT,
  duplicate_report     TEXT,
  conflict_track_uuids TEXT,
  skipped_members      INTEGER CHECK (skipped_members >= 0),
  result_track_uuid    TEXT,
  result_revision      INTEGER,
  duplicate_kind       TEXT CHECK (duplicate_kind IN ('exact','fingerprint')),
  created_at           INTEGER NOT NULL,
  updated_at           INTEGER NOT NULL,
  -- The expiry clock: set when the item moves forward or is handed back to the person.
  progress_at          INTEGER NOT NULL,
  auto_import          INTEGER NOT NULL DEFAULT 0 CHECK (auto_import IN (0,1)),
  -- The person wants the file although the library has its audio.
  import_duplicates    INTEGER NOT NULL DEFAULT 0 CHECK (import_duplicates IN (0,1)),
  hold_reason          TEXT CHECK (hold_reason IS NULL OR hold_reason IN ('needs_tags','check_incomplete','import_failed','same_audio_other_tags')),
  PRIMARY KEY (owner_id, item_uuid),
  UNIQUE (owner_id, batch_uuid, item_uuid),
  FOREIGN KEY (owner_id, batch_uuid) REFERENCES upload_batches(owner_id, batch_uuid) ON DELETE CASCADE,
  FOREIGN KEY (owner_id, batch_uuid, parent_item_uuid) REFERENCES upload_items(owner_id, batch_uuid, item_uuid) ON DELETE CASCADE,
  CHECK (parent_item_uuid IS NULL OR parent_item_uuid <> item_uuid),
  CHECK ((parent_item_uuid IS NULL) = (member_order_key = '')),
  CHECK (parent_item_uuid IS NOT NULL OR (expected_bytes IS NOT NULL AND expected_sha256 IS NOT NULL)),
  CHECK (kind IS NOT 'zip' OR parent_item_uuid IS NULL),
  CHECK (state <> 'expanded' OR kind IS 'zip'),
  CHECK (state <> 'failed' OR error_code IS NOT NULL),
  CHECK (state NOT IN ('imported','duplicate') OR result_track_uuid IS NOT NULL),
  CHECK (state <> 'imported' OR result_revision IS NOT NULL),
  CHECK ((duplicate_kind IS NOT NULL) = (state = 'duplicate')),
  CHECK (hold_reason IS NULL OR state = 'review_ready'),
  CHECK (conflict_track_uuids IS NULL OR state = 'duplicate_conflict')
);
CREATE INDEX IF NOT EXISTS idx_upload_items_list ON upload_items(owner_id, batch_uuid, selection_index, member_order_key, item_uuid);
CREATE INDEX IF NOT EXISTS idx_upload_items_parent ON upload_items(owner_id, batch_uuid, parent_item_uuid, state);
-- idx_upload_items_state serves the workers and the janitor across owners (ANY_OWNER by design).
CREATE INDEX IF NOT EXISTS idx_upload_items_state ON upload_items(state, progress_at);
-- idx_upload_items_part serves the start-up read of leftover part files: only the rows that name one.
CREATE INDEX IF NOT EXISTS idx_upload_items_part ON upload_items(owner_id, item_uuid) WHERE part_path IS NOT NULL;
-- idx_upload_items_result serves the acknowledgement rule.
CREATE INDEX IF NOT EXISTS idx_upload_items_result ON upload_items(owner_id, result_track_uuid) WHERE result_track_uuid IS NOT NULL;
-- idx_upload_items_check_queue serves the check claim. A ZIP's child is inserted
-- 'validating' with no source_path until it is published; the second condition keeps those out.
CREATE INDEX IF NOT EXISTS idx_upload_items_check_queue ON upload_items(owner_id, auto_import, progress_at, member_order_key, item_uuid) WHERE state = 'validating' AND source_path IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_upload_items_owner_state ON upload_items(owner_id, state, auto_import);
-- The janitor's hourly reads of ended items. Partial: a row is in them only while it is
-- ended (and, for the first, still names a file), so live items cost them nothing. The
-- state list is written out as database/uploads.py writes it (ENDED_STATES, in that order).
CREATE INDEX IF NOT EXISTS idx_upload_items_ended_staged ON upload_items(owner_id, batch_uuid, item_uuid) WHERE state IN ('imported', 'duplicate', 'expanded', 'expired', 'cancelled') AND (source_path IS NOT NULL OR part_path IS NOT NULL);
CREATE INDEX IF NOT EXISTS idx_upload_items_ended_updated ON upload_items(updated_at) WHERE state IN ('imported', 'duplicate', 'expanded', 'expired', 'cancelled');
CREATE INDEX IF NOT EXISTS idx_upload_items_digest ON upload_items(owner_id, expected_sha256) WHERE expected_sha256 IS NOT NULL;

-- upload_item_audio_identity: the audio-identity serializer's columns (IDENTITY_COLUMNS + FINGERPRINT_COLUMNS
-- in services/audio_identity.py) plus fp_failure_reason. A test fails if the columns diverge from
-- the serializer. The writer sets fp_state 'unavailable'/'failed' itself when there is no print.
-- A staged identity is always computed, never pending.
CREATE TABLE IF NOT EXISTS upload_item_audio_identity (
  owner_id          INTEGER NOT NULL REFERENCES users(id),
  item_uuid         TEXT NOT NULL,
  exact_state       TEXT NOT NULL CHECK (exact_state IN ('current','failed','unsupported')),
  exact_kind        TEXT CHECK (exact_kind IN ('pcm_sha256','pcm_float_sha256','packets_sha256')),
  exact_digest      TEXT,
  sample_rate_hz    INTEGER, channels INTEGER, bits_per_sample INTEGER,
  failure_reason    TEXT,
  computed_at       INTEGER NOT NULL,
  tool_versions     TEXT,
  fp_state          TEXT NOT NULL CHECK (fp_state IN ('current','unavailable','too_short','low_information','failed')),
  fp_algorithm      TEXT,
  fp_backend        TEXT,
  fp_duration_s     REAL CHECK (fp_duration_s > 0),
  fp_item_count     INTEGER,
  fp_data           BLOB,
  fp_failure_reason TEXT,
  PRIMARY KEY (owner_id, item_uuid),
  FOREIGN KEY (owner_id, item_uuid) REFERENCES upload_items(owner_id, item_uuid) ON DELETE CASCADE,
  CHECK (exact_state <> 'current' OR (exact_kind IS NOT NULL AND exact_digest IS NOT NULL)),
  CHECK (fp_state NOT IN ('current','low_information') OR (fp_data IS NOT NULL AND fp_duration_s IS NOT NULL AND fp_backend IS NOT NULL AND fp_algorithm IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS idx_upload_identity_exact ON upload_item_audio_identity(owner_id, exact_kind, exact_digest) WHERE exact_digest IS NOT NULL;

-- operation_receipts: one row per idempotent operation. Canonical request hash; result is stored only for a track_batch_edit, whose replay
-- returns it; the same uuid with a different hash is 409 operation_conflict. Keyed (owner_id, operation_uuid) so another user's uuid is
-- invisible. kind is an open set (each kind of operation adds its own). Never pruned, except an upload_auto_commit receipt (a commit the server made, with an
-- operation uuid no client ever saw), which goes with its finished journal.
CREATE TABLE IF NOT EXISTS operation_receipts (
  owner_id       INTEGER NOT NULL REFERENCES users(id),
  operation_uuid TEXT NOT NULL,
  kind           TEXT NOT NULL CHECK (kind <> ''),
  request_hash   TEXT NOT NULL CHECK (length(request_hash) = 64 AND request_hash NOT GLOB '*[^0-9a-f]*'),
  created_at     INTEGER NOT NULL,
  result         TEXT,
  PRIMARY KEY (owner_id, operation_uuid)
);

-- storage_reservations: the storage ledger, one row per reservation of bytes by one owner; subject_ref
-- names the job or item holding the bytes. AUTOINCREMENT so a released id is never reused. Logic: app/services/storage_ledger.py.
-- The index leads with owner_id because subject_ref (an item uuid) is unique only per owner.
CREATE TABLE IF NOT EXISTS storage_reservations (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  owner_id      INTEGER NOT NULL REFERENCES users(id),
  purpose       TEXT NOT NULL CHECK (purpose IN ('conversion','upload_receive','upload_source','upload_work_reserve','upload_work','upload_expand','import_unpack','tag_write')),
  subject_ref   TEXT,
  bytes         INTEGER NOT NULL CHECK (bytes >= 0),
  lease_boot_id TEXT,
  created_at    INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_storage_reservations_owner ON storage_reservations(owner_id, purpose, subject_ref, bytes);
CREATE INDEX IF NOT EXISTS idx_storage_reservations_purpose ON storage_reservations(purpose, bytes);

-- upload_item_acknowledgements: the frozen acknowledgements of an accepted commit. Kept as long
-- as the item, because a later item's commit guard reads them (the symmetric rule uses
-- the subject index).
CREATE TABLE IF NOT EXISTS upload_item_acknowledgements (
  owner_id     INTEGER NOT NULL REFERENCES users(id),
  item_uuid    TEXT NOT NULL,
  subject_kind TEXT NOT NULL CHECK (subject_kind IN ('library_track','staged_item')),
  subject_ref  TEXT NOT NULL,
  PRIMARY KEY (owner_id, item_uuid, subject_kind, subject_ref),
  FOREIGN KEY (owner_id, item_uuid) REFERENCES upload_items(owner_id, item_uuid) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_upload_acks_subject ON upload_item_acknowledgements(owner_id, subject_kind, subject_ref);

-- upload_commit_journal: the upload commit's publication journal, keyed by (owner_id, operation_uuid); it needs its
-- receipt. The identity columns are the audio-identity serializer's (IDENTITY_COLUMNS + FINGERPRINT_COLUMNS), NULL
-- until prepared; a NULL fp_state means the print is recomputed. cover_art_id has no FK: shared art may be
-- released and recovery re-resolves it. The item FK has no cascade, so an item cannot vanish
-- under its recovery record.
CREATE TABLE IF NOT EXISTS upload_commit_journal (
  owner_id                INTEGER NOT NULL REFERENCES users(id),
  operation_uuid          TEXT NOT NULL,
  item_uuid               TEXT NOT NULL,
  state                   TEXT NOT NULL CHECK (state IN ('committing','prepared','moved','imported','duplicate_conflict','failed')),
  base_review_version     INTEGER NOT NULL CHECK (base_review_version >= 0),
  reserved_track_uuid     TEXT NOT NULL,
  edits                   TEXT NOT NULL,
  write_tags              INTEGER NOT NULL CHECK (write_tags IN (0,1)),
  acknowledged_duplicates TEXT NOT NULL,
  source_path             TEXT NOT NULL,
  work_path               TEXT,
  final_path              TEXT,
  final_metadata          TEXT,
  cover_art_id            INTEGER,
  cover_art_created       INTEGER CHECK (cover_art_created IN (0,1)),
  exact_state             TEXT CHECK (exact_state IN ('current','failed','unsupported')),
  exact_kind              TEXT CHECK (exact_kind IN ('pcm_sha256','pcm_float_sha256','packets_sha256')),
  exact_digest            TEXT,
  sample_rate_hz          INTEGER, channels INTEGER, bits_per_sample INTEGER,
  failure_reason          TEXT,
  computed_at             INTEGER,
  tool_versions           TEXT,
  fp_state                TEXT CHECK (fp_state IN ('current','unavailable','too_short','low_information','failed')),
  fp_algorithm            TEXT,
  fp_backend              TEXT,
  fp_duration_s           REAL CHECK (fp_duration_s > 0),
  fp_item_count           INTEGER,
  fp_data                 BLOB,
  digest_check            TEXT CHECK (digest_check IN ('verified','changed','computed','unverified')),
  error_code              TEXT,
  lease_boot_id           TEXT,
  created_at              INTEGER NOT NULL,
  updated_at              INTEGER NOT NULL,
  decided_by              TEXT NOT NULL DEFAULT 'user' CHECK (decided_by IN ('user','server')),
  PRIMARY KEY (owner_id, operation_uuid),
  FOREIGN KEY (owner_id, operation_uuid) REFERENCES operation_receipts(owner_id, operation_uuid),
  FOREIGN KEY (owner_id, item_uuid) REFERENCES upload_items(owner_id, item_uuid)
);
CREATE INDEX IF NOT EXISTS idx_upload_journal_item ON upload_commit_journal(owner_id, item_uuid);
CREATE INDEX IF NOT EXISTS idx_upload_journal_queue ON upload_commit_journal(owner_id, decided_by, created_at, operation_uuid) WHERE state = 'committing';
CREATE INDEX IF NOT EXISTS idx_upload_journal_art ON upload_commit_journal(cover_art_id, owner_id) WHERE cover_art_id IS NOT NULL;

-- Deletion tables: keyed (owner_id, operation_uuid) like their
-- receipt. The aggregate job outcome is derived from the items; status here is
-- only the job lifecycle ('accepted' until every item is terminal, then
-- 'completed'). Receipts and jobs are kept until `users delete` removes the user's rows.
CREATE TABLE IF NOT EXISTS deletion_jobs (
  owner_id       INTEGER NOT NULL REFERENCES users(id),
  operation_uuid TEXT NOT NULL,
  created_at     INTEGER NOT NULL,
  status         TEXT NOT NULL CHECK (status IN ('accepted','completed')),
  -- The track without which nothing of the job is deleted; NULL: none.
  must_remain    TEXT,
  PRIMARY KEY (owner_id, operation_uuid),
  FOREIGN KEY (owner_id, operation_uuid) REFERENCES operation_receipts(owner_id, operation_uuid)
);
CREATE INDEX IF NOT EXISTS idx_deletion_jobs_list ON deletion_jobs(owner_id, created_at, operation_uuid);
-- A job is 'accepted' exactly while one of its items is pending or running.
CREATE INDEX IF NOT EXISTS idx_deletion_jobs_unfinished ON deletion_jobs(owner_id, created_at, operation_uuid) WHERE status = 'accepted';
-- The worker's claim walks unfinished jobs of every owner oldest first through this, so it never sorts the pending items.
CREATE INDEX IF NOT EXISTS idx_deletion_jobs_claim ON deletion_jobs(created_at, operation_uuid, owner_id) WHERE status = 'accepted';
-- Items: one row per target in request order (position); status is the per-target
-- outcome; lease_boot_id/cancel_requested are the claim columns. No cascade: a job
-- cannot be deleted under its items, nor an item under its journal row.
CREATE TABLE IF NOT EXISTS deletion_job_items (
  owner_id           INTEGER NOT NULL REFERENCES users(id),
  operation_uuid     TEXT NOT NULL,
  uuid_id            TEXT NOT NULL,
  position           INTEGER NOT NULL CHECK (position >= 0),
  base_revision      INTEGER NOT NULL,
  status             TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','running','deleted','already_deleted','conflict','busy','failed')),
  error_code         TEXT,
  tombstone_revision INTEGER,
  detail_json        TEXT,
  lease_boot_id      TEXT,
  cancel_requested   INTEGER NOT NULL DEFAULT 0 CHECK (cancel_requested IN (0,1)),
  title              TEXT,
  artist             TEXT,
  album              TEXT,
  PRIMARY KEY (owner_id, operation_uuid, uuid_id),
  UNIQUE (owner_id, operation_uuid, position),
  FOREIGN KEY (owner_id, operation_uuid) REFERENCES deletion_jobs(owner_id, operation_uuid),
  CHECK (status <> 'failed' OR error_code IS NOT NULL),
  CHECK (status NOT IN ('deleted','already_deleted') OR tombstone_revision IS NOT NULL)
);
-- Items are kept until `users delete` removes the user's rows: the worker's idle poll (claim_next_deletion_item) reads only the pending ones through this.
CREATE INDEX IF NOT EXISTS idx_deletion_job_items_pending ON deletion_job_items(owner_id, operation_uuid, position) WHERE status = 'pending';
-- Journal: the deletion's file journal; its existence is the
-- pending-deletion marker read by live_tracks. It outlives the track row until
-- storage cleanup, so it has no FK to tracks. The master's size and time of change,
-- which a rename and another mount keep, and the quarantine path are required
-- unless the master was already missing; cover_art_id has no FK (shared art may
-- be released).
CREATE TABLE IF NOT EXISTS deletion_journal (
  owner_id        INTEGER NOT NULL REFERENCES users(id),
  operation_uuid  TEXT NOT NULL,
  uuid_id         TEXT NOT NULL UNIQUE,
  original_path   TEXT NOT NULL,
  quarantine_path TEXT,
  base_revision   INTEGER NOT NULL,
  src_size        INTEGER,
  src_mtime_ns    INTEGER,
  cover_art_id    INTEGER,
  master_missing  INTEGER NOT NULL CHECK (master_missing IN (0,1)),
  stage           TEXT NOT NULL CHECK (stage IN ('intent','moved','committed')),
  created_at      INTEGER NOT NULL,
  updated_at      INTEGER NOT NULL,
  PRIMARY KEY (owner_id, operation_uuid, uuid_id),
  FOREIGN KEY (owner_id, operation_uuid, uuid_id) REFERENCES deletion_job_items(owner_id, operation_uuid, uuid_id),
  CHECK (master_missing = 1 OR (quarantine_path IS NOT NULL AND src_size IS NOT NULL AND src_mtime_ns IS NOT NULL)),
  CHECK (master_missing = 0 OR quarantine_path IS NULL)
);
-- The journal is written under the track lock before the catalog delete, so at
-- insert it must name a catalog row of the same owner (an unknown, foreign or
-- already-deleted uuid never gets one); afterwards its owner and track never
-- change. These are the schema's first triggers.
CREATE TRIGGER IF NOT EXISTS deletion_journal_names_own_track BEFORE INSERT ON deletion_journal
WHEN NOT EXISTS (SELECT 1 FROM tracks WHERE uuid_id = NEW.uuid_id AND owner_id = NEW.owner_id)
BEGIN
  SELECT RAISE(ABORT, 'deletion_journal must name a track of its owner');
END;
CREATE TRIGGER IF NOT EXISTS deletion_journal_keeps_its_track BEFORE UPDATE OF owner_id, uuid_id ON deletion_journal
WHEN NEW.owner_id IS NOT OLD.owner_id OR NEW.uuid_id IS NOT OLD.uuid_id
BEGIN
  SELECT RAISE(ABORT, 'deletion_journal owner and track never change');
END;
-- One liveness definition: every query that must skip a track with a pending deletion reads this view (all of them are in app/database/ and services/duplicate_detection.py); the pending-deletion marker is a deletion_journal row, and no consumer writes its own predicate.
CREATE VIEW IF NOT EXISTS live_tracks AS SELECT id, uuid_id, owner_id, file_path FROM tracks
  WHERE NOT EXISTS (SELECT 1 FROM deletion_journal d WHERE d.uuid_id = tracks.uuid_id);

-- One Last.fm connection per user; secrets are Fernet ciphertext, never plaintext.
CREATE TABLE IF NOT EXISTS lastfm_connections (
  owner_id                 INTEGER NOT NULL UNIQUE REFERENCES users(id),
  connection_id            TEXT,
  account_name             TEXT,
  session_key_enc          TEXT,
  opted_in                 INTEGER NOT NULL DEFAULT 0 CHECK (opted_in IN (0,1)),
  needs_reconnect          INTEGER NOT NULL DEFAULT 0 CHECK (needs_reconnect IN (0,1)),
  pending_token_enc        TEXT,
  pending_token_expires_at INTEGER,
  created_at               INTEGER NOT NULL,
  updated_at               INTEGER NOT NULL,
  CHECK ((connection_id IS NULL AND account_name IS NULL AND session_key_enc IS NULL)
      OR (connection_id IS NOT NULL AND account_name IS NOT NULL AND session_key_enc IS NOT NULL)),
  CHECK ((pending_token_enc IS NULL) = (pending_token_expires_at IS NULL)),
  CHECK (opted_in = 0 OR session_key_enc IS NOT NULL)
);

-- The scrobble outbox. The frozen payload is exactly what is sent; there is no link to the track. idx_scrobble_outbox_owner serves a user's reads, idx_scrobble_outbox_due the sender's due scan, idx_scrobble_outbox_alone the read of the next row sent alone, idx_scrobble_outbox_done the prune of done rows.
CREATE TABLE IF NOT EXISTS scrobble_outbox (
  event_uuid    TEXT NOT NULL PRIMARY KEY,
  owner_id      INTEGER NOT NULL REFERENCES users(id),
  payload       TEXT NOT NULL CHECK (json_valid(payload) AND json_type(payload) = 'object'),
  listened_at_s INTEGER NOT NULL,
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','sent','ignored','failed','dropped')),
  result_code   TEXT,
  attempts      INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  alone         INTEGER NOT NULL DEFAULT 0 CHECK (alone IN (0,1)),
  created_at    INTEGER NOT NULL,
  done_at       INTEGER,
  CHECK ((status = 'pending') = (done_at IS NULL)),
  CHECK ((status IN ('pending','sent')) = (result_code IS NULL)),
  CHECK (status <> 'dropped' OR result_code IN ('too_many_tries','too_old','no_answer'))
);
CREATE INDEX IF NOT EXISTS idx_scrobble_outbox_owner ON scrobble_outbox(owner_id, status, listened_at_s);
CREATE INDEX IF NOT EXISTS idx_scrobble_outbox_due ON scrobble_outbox(owner_id, created_at, listened_at_s) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS idx_scrobble_outbox_alone ON scrobble_outbox(owner_id, listened_at_s, created_at, event_uuid) WHERE status = 'pending' AND alone = 1;
CREATE INDEX IF NOT EXISTS idx_scrobble_outbox_done ON scrobble_outbox(done_at) WHERE status <> 'pending';

PRAGMA user_version = 1;
COMMIT;
