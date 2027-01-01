part of 'database.dart';

// ── SELECT columns for track queries ────────────────────────────────────

const trackSelectColumns =
    'tm.uuid_id, tm.title, tm.artist, tm.album, tm.album_artist, '
    'tm.artist_id, tm.album_id, '
    'tm.year, tm.date, tm.genre, tm.track_number, tm.disc_number, '
    'tm.codec, tm.duration, tm.bitrate_kbps, tm.sample_rate_hz, '
    'tm.channels, tm.has_album_art, tm.cover_art_id, t.file_path, '
    't.created_at, t.last_updated, '
    't.revision, t.master_size_bytes, t.bit_depth, '
    't.downloaded_bitrate_kbps, t.file_size_bytes, t.downloaded_quality, '
    't.downloaded_at_revision, t.downloaded_codec, '
    't.stale_dismissed_at_revision, '
    't.damaged_file_path';

/// SQL test, over a `tracks` row aliased `t`, for a download the app can
/// use: the file is recorded and not marked damaged.
/// The one definition behind every "is it downloaded?" rule (the Downloaded
/// filter, counts, stale downloads, playback entries). Must agree with
/// `TrackUI.isDownloaded`.
const usableDownloadPredicate =
    '(t.file_path IS NOT NULL AND t.damaged_file_path IS NULL)';

/// SQL test, over a `trackmetadata` row aliased `tm`, for a track whose file
/// on the server is FLAC. False or NULL for an unknown codec. NOCASE as in
/// `AudioCodecFamily.of`, which ignores case too. The `+` keeps SQLite from
/// taking the FLAC tracks for few and sorting them, instead of reading the
/// index of the list's order.
const _flacPredicate = "(+tm.codec = 'flac' COLLATE NOCASE)";

/// SQL form of `AlbumUI.isSingleGrouping`, over an `albums` row aliased `a`.
/// By design a single is a track that has an artist but no album tag, or a
/// blank one, so the track count plays no part: a named album with one track is
/// not a single, even a released single tagged with its own name. A badly
/// tagged single is fixed in its tags.
const singleGroupingPredicate = '(a.is_single_grouping = 1)';

/// SQL form of the stale-download rule, over a `tracks` row aliased `t`: the
/// track has a downloaded file, its revision moved past the one the file is
/// current as of, and the user hasn't dismissed this particular change.
/// NULL `revision`/`downloaded_at_revision` compare as NULL (= not stale).
/// Must agree with `TrackUI.isStaleDownload` -- the Dart mirror used on
/// already-loaded rows; `test/models/ui/track_ui_test.dart` asserts the two
/// agree over every null/ordering combination.
const staleDownloadPredicate =
    '$usableDownloadPredicate '
    'AND t.revision > t.downloaded_at_revision '
    'AND (t.stale_dismissed_at_revision IS NULL '
    'OR t.revision > t.stale_dismissed_at_revision)';

/// SQL test, over a `history_events` row, for a listen of a track, however
/// short.
const listenPredicate =
    "(kind = '${HistoryKind.play}' AND entity_type = 'track')";

/// SQL tests, over a track `tm` and `t`, that the tracks every one of
/// [filters] keeps pass; empty when that is every track.
List<String> _filterPredicates(Set<LibraryFilter> filters) => [
  for (final filter in filters)
    ?switch (filter) {
      LibraryFilter.all => null,
      LibraryFilter.downloaded => usableDownloadPredicate,
      LibraryFilter.notOnDevice => 'NOT $usableDownloadPredicate',
      LibraryFilter.flacOnly => _flacPredicate,
    },
];

/// SQL `EXISTS` test: some track whose `trackmetadata.[column]` equals
/// [owner] is kept by every one of [filters].
String _hasTrack(String column, String owner, Set<LibraryFilter> filters) {
  final predicates = _filterPredicates(filters);
  final kept = predicates.isEmpty
      ? ''
      : 'INNER JOIN tracks t ON tm.uuid_id = t.uuid_id '
            'AND ${predicates.join(' AND ')} ';
  return 'EXISTS (SELECT 1 FROM trackmetadata tm $kept'
      'WHERE tm.$column = $owner)';
}

/// SQL `EXISTS` test: some track whose `trackmetadata.[column]` equals
/// [owner] has a downloaded file. The one definition of "has downloads",
/// shared by browse and search so the Downloaded filter means the same thing
/// on every surface.
String hasDownloadedTrack(String column, String owner) =>
    _hasTrack(column, owner, const {LibraryFilter.downloaded});

/// SQL aggregate: the sum of [column], NULL when a row has no value or there
/// is no row. [filter] is the `FILTER` clause that picks the rows.
String _completeSum(String column, [String filter = '']) =>
    'CASE WHEN COUNT($column) $filter = COUNT(*) $filter '
    'THEN SUM($column) $filter END';

/// SQL aggregate: the one value of [column] all rows have, NULL when a row
/// has none or another, or there is no row. [filter] as in [_completeSum].
String _sharedValue(String column, [String filter = '']) =>
    'CASE WHEN COUNT($column) $filter = COUNT(*) $filter '
    'AND MIN($column) $filter = MAX($column) $filter '
    'THEN MIN($column) $filter END';

/// Joins as `found` the rows that [matches], of [_SearchTable.matches], gives,
/// where [id] is a row's `match_id`; the lower its `match_rank`, the better it
/// matches. The LIMIT keeps SQLite from folding the subquery into the list and
/// searching again for every row of it.
String _foundJoin(String matches, String id) =>
    ' INNER JOIN ($matches LIMIT -1) AS found ON found.match_id = $id';

/// Joins as `played` the `last_played_at` of [id]: the time of the newest
/// listen of the tracks whose `trackmetadata.[column]` it is, or null. The
/// listens are grouped by track first, so a track is looked up once.
String _playedJoin(String column, String id) =>
    ' LEFT JOIN (SELECT tm.$column AS owner, '
    'MAX(h.last_played_at) AS last_played_at '
    'FROM (SELECT entity_ref, MAX(occurred_at) AS last_played_at '
    'FROM history_events WHERE $listenPredicate GROUP BY entity_ref) AS h '
    'INNER JOIN trackmetadata AS tm ON tm.uuid_id = h.entity_ref '
    'GROUP BY tm.$column) AS played ON played.owner = $id';

/// Joins as `newest` the `added_at` of [id]: the newest `created_at` among
/// the tracks whose `trackmetadata.[column]` it is.
String _newestJoin(String column, String id) =>
    ' INNER JOIN (SELECT tm.$column AS owner, MAX(t.created_at) AS added_at '
    'FROM trackmetadata AS tm '
    'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
    'GROUP BY tm.$column) AS newest ON newest.owner = $id';

/// Scalar subquery picking the cover art for the tracks whose
/// `trackmetadata.[column]` equals [owner]: the lowest-numbered track with
/// art. With [downloadedOnly] only downloaded tracks qualify, and with
/// [downloadedFirst] they go before the others; any other `cover_art_id` may
/// belong to a streaming-only track and resolving it needs a network round
/// trip. Shared by browse and search so an artist or album shows the same cover
/// in both.
String _coverArtSubquery(
  String column,
  String owner, {
  required bool downloadedOnly,
  bool downloadedFirst = false,
}) {
  final readsDownloads = downloadedOnly || downloadedFirst;
  return 'SELECT tm.cover_art_id FROM trackmetadata tm '
      '${readsDownloads ? _joinedTracks : ''}'
      'WHERE tm.$column = $owner '
      'AND tm.has_album_art = 1 '
      'AND tm.cover_art_id IS NOT NULL '
      '${downloadedOnly ? 'AND $usableDownloadPredicate ' : ''}'
      'ORDER BY ${downloadedFirst ? '$usableDownloadPredicate DESC, ' : ''}'
      'tm.track_number ASC, tm.uuid_id ASC '
      'LIMIT 1';
}

const _joinedTracks = 'INNER JOIN tracks t ON tm.uuid_id = t.uuid_id ';

/// The one album display projection (browse, search, by-ID). Rows alias the
/// album `a` and its artist `ar`. Uses the same cover rule everywhere, so a
/// result shows the same art as its browse card (and, filtered, art that
/// resolves offline).
String _albumProjection({
  bool downloadedOnly = false,
  bool downloadedArtFirst = false,
}) {
  final coverArt = _coverArtSubquery(
    'album_id',
    'a.id',
    downloadedOnly: downloadedOnly,
    downloadedFirst: downloadedArtFirst,
  );
  return 'SELECT a.id, a.name, ar.name AS artist, a.artist_id, '
      'a."year", a.is_single_grouping, '
      '($coverArt) AS cover_art_id '
      'FROM albums a '
      'JOIN artists ar ON a.artist_id = ar.id';
}

/// The one artist display projection. Rows come from `artists`.
String _artistProjection({
  bool downloadedOnly = false,
  bool downloadedArtFirst = false,
}) {
  final coverArt = _coverArtSubquery(
    'artist_id',
    'artists.id',
    downloadedOnly: downloadedOnly,
    downloadedFirst: downloadedArtFirst,
  );
  return 'SELECT id, name, '
      '($coverArt) AS cover_art_id '
      'FROM artists';
}

/// FTS-relevant values of one trackmetadata row (see
/// [AppDatabase.readSearchBeforeWrite]).
typedef TrackFtsEntry = ({
  int rowid,
  String title,
  String artist,
  String album,
});

/// The MATCH expression that finds the rows with every word of [rawQuery],
/// which is not blank: each from the start of a word, or in a script without
/// spaces wherever it stands in a name.
String prepareFtsQuery(String rawQuery) {
  final terms = rawQuery.trim().split(RegExp(r'\s+'));
  return terms
      .map((t) => '"${indexedText(t).replaceAll('"', '""')}"*')
      .join(' ');
}
