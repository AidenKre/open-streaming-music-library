part of 'database.dart';

/// Of the tracks of an album or an artist, how many the library has and how
/// many have a usable download, those by the codec of the file (null: not
/// known).
typedef DownloadCounts = ({
  int total,
  int downloaded,
  Map<String?, int> codecs,
});

/// The columns of `tracks` that hold the path of a file the track owns.
const _ownedPathColumns = ['file_path', 'damaged_file_path'];

mixin _DownloadStateQueries on _$AppDatabase {
  /// Dismisses the stale-download warning for [uuidIds] as of each track's
  /// CURRENT revision -- stamping `staleDismissedAtRevision` (not a bool) so
  /// the warning re-arms if the track changes on the server again later.
  /// Unknown uuids are ignored. One statement, so there's no read-then-write
  /// window for a concurrent `/changes` upsert to slip a newer revision into
  /// (which would silently dismiss a change the user never saw). The ids are
  /// one variable, a JSON list: a long list would pass SQLite's limit.
  Future<void> dismissStaleDownloads(Iterable<String> uuidIds) async {
    final ids = uuidIds.toList(growable: false);
    if (ids.isEmpty) return;
    await customUpdate(
      'UPDATE tracks SET stale_dismissed_at_revision = revision '
      'WHERE uuid_id IN (SELECT value FROM json_each(?))',
      variables: [Variable.withString(jsonEncode(ids))],
      updates: {tracks},
      updateKind: UpdateKind.update,
    );
  }

  Future<void> dismissStaleDownload(String uuidId) =>
      dismissStaleDownloads([uuidId]);

  /// Live list of downloaded tracks that are stale ([staleDownloadPredicate])
  /// -- filtered in SQL so the always-on banner watch doesn't map every
  /// downloaded track on each emission.
  Stream<List<QueryRow>> watchStaleDownloads() {
    return customSelect(
      'SELECT $trackSelectColumns '
      'FROM trackmetadata AS tm '
      'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
      'WHERE $staleDownloadPredicate '
      'ORDER BY ${_orderText('tm.title')}, tm.uuid_id',
      readsFrom: {trackmetadata, tracks},
    ).watch();
  }

  /// Downloads that failed to play although their file exists, kept for the
  /// user to re-download or delete.
  Stream<List<QueryRow>> watchDamagedDownloads() {
    return customSelect(
      'SELECT $trackSelectColumns '
      'FROM trackmetadata AS tm '
      'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
      'WHERE t.damaged_file_path IS NOT NULL '
      'ORDER BY ${_orderText('tm.title')}, tm.uuid_id',
      readsFrom: {trackmetadata, tracks},
    ).watch();
  }

  /// Every local file a track owns (its download and a kept damaged copy),
  /// distinct; rows in the order SQLite returns them, within a row
  /// `file_path` before `damaged_file_path`. All tracks when [uuids] is
  /// null; an empty [uuids] reads nothing. Run it inside
  /// the caller's transaction, before the row is cleared or deleted. This is
  /// the one reader of "which files does a track own"; a new path column is
  /// added to [_ownedPathColumns] (and to `clearedDownloadColumns`).
  Future<List<String>> ownedTrackFilePaths({Iterable<String>? uuids}) async {
    final columns = _ownedPathColumns.join(', ');
    final ownsFile = _ownedPathColumns
        .map((column) => '$column IS NOT NULL')
        .join(' OR ');
    final List<QueryRow> rows;
    if (uuids == null) {
      rows = await customSelect(
        'SELECT $columns FROM tracks WHERE $ownsFile',
        readsFrom: {tracks},
      ).get();
    } else {
      final list = uuids.toList(growable: false);
      if (list.isEmpty) return const [];
      final placeholders = List.filled(list.length, '?').join(', ');
      rows = await customSelect(
        'SELECT $columns FROM tracks '
        'WHERE uuid_id IN ($placeholders) AND ($ownsFile)',
        variables: list.map(Variable.withString).toList(),
        readsFrom: {tracks},
      ).get();
    }
    return <String>{
      for (final row in rows)
        for (final column in _ownedPathColumns)
          ?row.readNullable<String>(column),
    }.toList();
  }

  /// Stores the path in [folder] of each file that is gone from its stored path
  /// and lies in [folder] under the same name. A file found in neither place
  /// keeps its path.
  Future<void> updatePathsOfMovedFiles(String folder) async {
    // The new path of the file stored as [path]; null when it keeps its own.
    Future<String?> movedTo(String path) async {
      if (p.dirname(path) == folder) return null;
      final moved = p.join(folder, p.basename(path));
      if (await File(path).exists() || !await File(moved).exists()) return null;
      return moved;
    }

    final stored = [
      for (final column in _ownedPathColumns)
        for (final row in await customSelect(
          'SELECT $column FROM tracks WHERE $column IS NOT NULL',
        ).get())
          (column: column, path: row.read<String>(column)),
    ];
    final entries = await select(ownedFileCleanupEntries).get();
    // Every file is looked at before the one write, which is all or nothing.
    final movedFiles = await askInGroups(
      stored,
      (file) async => (file: file, to: await movedTo(file.path)),
    );
    final movedEntries = await askInGroups(
      entries,
      (entry) async => (id: entry.id, to: await movedTo(entry.path)),
    );
    await batch((batch) {
      for (final (:file, :to) in movedFiles) {
        if (to == null) continue;
        batch.customStatement(
          'UPDATE tracks SET ${file.column} = ? WHERE ${file.column} = ?',
          [to, file.path],
          [TableUpdate.onTable(tracks, kind: UpdateKind.update)],
        );
      }
      for (final (:id, :to) in movedEntries) {
        if (to == null) continue;
        batch.update(
          ownedFileCleanupEntries,
          OwnedFileCleanupEntriesCompanion(path: Value(to)),
          where: (e) => e.id.equals(id),
        );
      }
    });
  }

  /// The usable downloads, counted again whenever one is added or deleted.
  Stream<DownloadsUsage> watchDownloadedStats() {
    return customSelect(
      'SELECT COUNT(*) AS c, '
      '${_completeSum('t.file_size_bytes')} AS bytes, '
      '${_sharedValue('t.downloaded_quality')} AS quality '
      'FROM tracks AS t WHERE $usableDownloadPredicate',
      readsFrom: {tracks},
    ).watchSingle().map((row) {
      final trackCount = row.read<int>('c');
      return DownloadsUsage(
        trackCount: trackCount,
        // The sum of no rows is NULL, which is not unknown here.
        bytes: trackCount == 0 ? 0 : row.readNullable<int>('bytes'),
        quality: row.readNullable<String>('quality'),
      );
    });
  }

  /// Reactive rows of the downloads of each album that has one, or only of
  /// [albumIds], for `AlbumDownloads.fromQueryRow`: the first [limit] by size,
  /// largest first and unknown last, then in [equalSizes] order.
  /// `album_count` is their number without the limit. The ids are one
  /// variable, a JSON list: a long list would pass SQLite's limit on variables.
  Stream<List<QueryRow>> watchDownloadsByAlbum({
    required List<AlbumOrderParameter> equalSizes,
    Iterable<int>? albumIds,
    int? limit,
  }) {
    final order = [
      _orderTerm(
        'downloaded_bytes',
        isAscending: false,
        isName: false,
        nullsLast: true,
      ),
      for (final o in equalSizes) _albumOrderTerm(o, _albumColRef(o.column)),
    ];
    return customSelect(
      'SELECT a.id, a.name, COUNT(*) AS track_count, '
      '${_completeSum('t.file_size_bytes')} AS downloaded_bytes, '
      'COUNT(*) OVER () AS album_count '
      'FROM albums AS a '
      'INNER JOIN trackmetadata AS tm ON tm.album_id = a.id '
      'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
      'WHERE $usableDownloadPredicate AND NOT $singleGroupingPredicate '
      '${albumIds == null ? '' : 'AND a.id IN '
                '(SELECT value FROM json_each(?)) '}'
      'GROUP BY a.id ORDER BY ${order.join(', ')} LIMIT ? OFFSET ?',
      variables: [
        if (albumIds != null) Variable.withString(jsonEncode([...albumIds])),
        ..._pageVariables(limit, 0),
      ],
      readsFrom: {albums, trackmetadata, tracks},
    ).watch();
  }

  /// The cover ids of [uuids] whose track has a download (a file or a kept
  /// damaged copy).
  Future<Set<int>> downloadedCoverArtIds(List<String> uuids) async {
    if (uuids.isEmpty) return const {};
    final placeholders = List.filled(uuids.length, '?').join(', ');
    final rows = await customSelect(
      'SELECT DISTINCT tm.cover_art_id AS id FROM trackmetadata tm '
      'INNER JOIN tracks t ON t.uuid_id = tm.uuid_id '
      'WHERE t.uuid_id IN ($placeholders) AND tm.cover_art_id IS NOT NULL '
      'AND (t.file_path IS NOT NULL OR t.damaged_file_path IS NOT NULL)',
      variables: uuids.map(Variable.withString).toList(),
      readsFrom: {tracks, trackmetadata},
    ).get();
    return {for (final r in rows) r.read<int>('id')};
  }

  /// Whether a track with a download (a file or a kept damaged copy) shows
  /// cover [coverArtId].
  Future<bool> coverArtUsedByDownload(int coverArtId) async {
    final row = await customSelect(
      'SELECT 1 FROM trackmetadata tm '
      'INNER JOIN tracks t ON t.uuid_id = tm.uuid_id '
      'WHERE tm.cover_art_id = ? '
      'AND (t.file_path IS NOT NULL OR t.damaged_file_path IS NOT NULL) '
      'LIMIT 1',
      variables: [Variable.withInt(coverArtId)],
      readsFrom: {tracks, trackmetadata},
    ).getSingleOrNull();
    return row != null;
  }

  // ── Download status aggregates ────────────────────────────────────────

  /// Download counts for every album in one grouped query, by album id; an
  /// album is "fully downloaded" iff `downloaded == total && total > 0`. Lets
  /// the UI batch all visible album cards into a single read instead of one
  /// query per card.
  Future<Map<int, DownloadCounts>> getAllAlbumDownloadCounts() =>
      _downloadCountsByColumn('album_id');

  /// Download counts for every artist in one grouped query.
  Future<Map<int, DownloadCounts>> getAllArtistDownloadCounts() =>
      _downloadCountsByColumn('artist_id');

  /// The counts by [groupColumn], for every (non-null) group. [groupColumn]
  /// is a hardcoded internal literal ('album_id'/'artist_id') — never user
  /// input — so interpolating it is safe.
  Future<Map<int, DownloadCounts>> _downloadCountsByColumn(
    String groupColumn,
  ) async {
    // Without a usable download the codec column says nothing.
    final rows = await customSelect(
      'SELECT tm.$groupColumn AS aid, COUNT(*) AS n, '
      '($usableDownloadPredicate) AS is_downloaded, '
      'CASE WHEN $usableDownloadPredicate THEN t.downloaded_codec END '
      'AS codec '
      'FROM trackmetadata tm '
      'INNER JOIN tracks t ON tm.uuid_id = t.uuid_id '
      'WHERE tm.$groupColumn IS NOT NULL '
      'GROUP BY 1, 3, 4',
      readsFrom: {trackmetadata, tracks},
    ).get();
    final totals = <int, int>{};
    final codecs = <int, Map<String?, int>>{};
    for (final r in rows) {
      final id = r.read<int>('aid');
      final n = r.read<int>('n');
      totals[id] = (totals[id] ?? 0) + n;
      if (r.read<bool>('is_downloaded')) {
        (codecs[id] ??= {})[r.readNullable<String>('codec')] = n;
      }
    }
    return {
      for (final MapEntry(key: id, value: total) in totals.entries)
        id: (
          total: total,
          downloaded: codecs[id]?.values.sum ?? 0,
          codecs: codecs[id] ?? const {},
        ),
    };
  }
}
