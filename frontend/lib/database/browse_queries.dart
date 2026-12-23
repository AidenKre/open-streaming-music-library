part of 'database.dart';

mixin _BrowseQueries on _$AppDatabase {
  // ── Track queries ─────────────────────────────────────────────────────

  /// The tracks [filter] keeps, in [orderBy] order: after [offset], at most
  /// [limit] (null: all the rest).
  Selectable<QueryRow> _selectTracks(
    _TrackFilter filter, {
    List<OrderParameter> orderBy = const [],
    int? limit,
    int offset = 0,
  }) {
    final _TrackFilter(:artistId, :albumId, :singlesOnly) = filter;
    if (albumId != null && artistId == null) {
      throw ArgumentError('Cannot filter by album without artist');
    }

    final vars = <Variable>[];
    final whereClauses = <String>[];

    for (final param in filter.searchParams) {
      final alias = aliasMap(param.column);
      if (param.value == null) {
        whereClauses.add('$alias."${param.column}" IS NULL');
      } else {
        whereClauses.add('$alias."${param.column}" ${param.operator} ?');
        vars.add(_variableFrom(param.value!));
      }
    }

    if (artistId != null) {
      whereClauses.add('tm."artist_id" = ?');
      vars.add(Variable.withInt(artistId));
    }
    if (albumId != null) {
      whereClauses.add('tm."album_id" = ?');
      vars.add(Variable.withInt(albumId));
    }

    if (filter.downloadedOnly) {
      whereClauses.add(usableDownloadPredicate);
    }

    final ftsQuery = prepareFtsQuery(filter.text ?? '');
    if (ftsQuery.isNotEmpty) {
      whereClauses.add(
        'tm.rowid IN (SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH ?)',
      );
      vars.add(Variable.withString(ftsQuery));
    }

    var sql =
        'SELECT $trackSelectColumns '
        'FROM trackmetadata AS tm '
        'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id';

    if (singlesOnly) {
      sql += ' INNER JOIN albums AS a ON tm.album_id = a.id';
      whereClauses.add(singleGroupingPredicate);
    }

    if (whereClauses.isNotEmpty) {
      sql += ' WHERE ${whereClauses.join(' AND ')}';
    }

    if (orderBy.isNotEmpty) {
      sql += ' ORDER BY ${trackOrderClause(orderBy)}';
    }

    if (limit != null || offset > 0) {
      sql += ' LIMIT ? OFFSET ?';
      vars.addAll(_pageVariables(limit, offset));
    }

    return customSelect(
      sql,
      variables: vars,
      readsFrom: {trackmetadata, tracks, if (singlesOnly) albums},
    );
  }

  Future<List<QueryRow>> getTracks({
    List<SearchParameter> searchParams = const [],
    List<OrderParameter> orderBy = const [],
    int? artistId,
    int? albumId,
    int? limit,
    bool downloadedOnly = false,
  }) {
    final filter = _TrackFilter(
      searchParams: searchParams,
      artistId: artistId,
      albumId: albumId,
      downloadedOnly: downloadedOnly,
    );
    return _selectTracks(filter, orderBy: orderBy, limit: limit).get();
  }

  /// Reactive window of [limit] tracks in display order, after [offset].
  /// Re-emits on any write to the read tables, so edits/sync reflect without a
  /// refresh.
  Stream<List<QueryRow>> watchTracks({
    List<OrderParameter> orderBy = const [],
    int? artistId,
    int? albumId,
    int? limit,
    int offset = 0,
    bool downloadedOnly = false,
  }) {
    final filter = _TrackFilter(
      artistId: artistId,
      albumId: albumId,
      downloadedOnly: downloadedOnly,
    );
    return _selectTracks(
      filter,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    ).watch();
  }

  Future<List<QueryRow>> getTrackByUuid(String uuid) {
    return getTracks(
      searchParams: [
        SearchParameter(column: 'uuid_id', operator: '=', value: uuid),
      ],
      limit: 1,
    );
  }

  /// Live form of [getTrackByUuid]: re-emits when the track's rows change
  /// (e.g. a `/changes` pull lands a not-yet-synced track).
  Stream<List<QueryRow>> watchTrackByUuid(String uuid) {
    final filter = _TrackFilter(
      searchParams: [
        SearchParameter(column: 'uuid_id', operator: '=', value: uuid),
      ],
    );
    return _selectTracks(filter, limit: 1).watch();
  }

  /// Reactive page of the tracks whose album is a single grouping. A non-blank
  /// [query] keeps those the search index finds for it.
  Stream<List<QueryRow>> watchSingles({
    required List<OrderParameter> orderBy,
    int? artistId,
    String? query,
    int? limit,
    int offset = 0,
  }) {
    return _selectTracks(
      _TrackFilter(artistId: artistId, singlesOnly: true, text: query),
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    ).watch();
  }

  // ── Recently added ────────────────────────────────────────────────────

  /// Reactive page of the albums that have a track, single groupings left out.
  /// [newestFirst] puts the latest `added_at` (see [_watchByNewestTrack])
  /// ahead of [orderBy].
  Stream<List<QueryRow>> watchAlbumsByAdded({
    required List<AlbumOrderParameter> orderBy,
    required bool newestFirst,
    int? limit,
    int offset = 0,
  }) {
    return _watchByNewestTrack(
      '${_albumProjection(downloadedOnly: false)} '
          'WHERE NOT $singleGroupingPredicate',
      'album_id',
      orderBy: [
        if (newestFirst) 'added_at DESC',
        for (final o in orderBy) _albumOrderTerm(o, '"${o.column}"'),
      ],
      limit: limit,
      offset: offset,
      readsFrom: {albums, artists, trackmetadata, tracks},
    );
  }

  /// The artists' form of [watchAlbumsByAdded].
  Stream<List<QueryRow>> watchArtistsByAdded({
    required List<ArtistOrderParameter> orderBy,
    required bool newestFirst,
    int? limit,
    int offset = 0,
  }) {
    return _watchByNewestTrack(
      _artistProjection(downloadedOnly: false),
      'artist_id',
      orderBy: [
        if (newestFirst) 'added_at DESC',
        ...orderBy.map(_artistOrderTerm),
      ],
      limit: limit,
      offset: offset,
      readsFrom: {artists, trackmetadata, tracks},
    );
  }

  /// The [projection] rows that have a track, each with `added_at`: the newest
  /// `created_at` among the tracks whose `trackmetadata.[column]` is its id.
  Stream<List<QueryRow>> _watchByNewestTrack(
    String projection,
    String column, {
    required List<String> orderBy,
    required int? limit,
    required int offset,
    required Set<TableInfo<Table, Object?>> readsFrom,
  }) {
    return customSelect(
      'SELECT listed.*, newest.added_at FROM ($projection) AS listed '
      'INNER JOIN (SELECT tm.$column AS owner, MAX(t.created_at) AS added_at '
      'FROM trackmetadata AS tm '
      'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
      'GROUP BY tm.$column) AS newest ON newest.owner = listed.id '
      'ORDER BY ${orderBy.join(', ')} '
      'LIMIT ? OFFSET ?',
      variables: _pageVariables(limit, offset),
      readsFrom: readsFrom,
    ).watch();
  }

  /// By-ID album resolver: one query over the shared album projection,
  /// returned in the order of [ids] with missing ids dropped.
  /// [downloadedArtOnly] picks the cover from usable downloads only (the
  /// offline local-art variant, the same subquery the Downloaded grids use);
  /// it does NOT filter membership.
  Future<List<QueryRow>> getAlbumsByIds(
    List<int> ids, {
    bool downloadedArtOnly = false,
  }) async {
    if (ids.isEmpty) return [];
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await customSelect(
      '${_albumProjection(downloadedOnly: downloadedArtOnly)} '
      'WHERE a.id IN ($placeholders)',
      variables: ids.map(Variable.withInt).toList(),
      readsFrom: {albums, artists, trackmetadata, tracks},
    ).get();
    final byId = {for (final row in rows) row.read<int>('id'): row};
    return [
      for (final id in ids)
        if (byId.containsKey(id)) byId[id]!,
    ];
  }

  /// By-ID artist resolver; same contract as [getAlbumsByIds].
  Future<List<QueryRow>> getArtistsByIds(
    List<int> ids, {
    bool downloadedArtOnly = false,
  }) async {
    if (ids.isEmpty) return [];
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await customSelect(
      '${_artistProjection(downloadedOnly: downloadedArtOnly)} '
      'WHERE id IN ($placeholders)',
      variables: ids.map(Variable.withInt).toList(),
      readsFrom: {artists, trackmetadata, tracks},
    ).get();
    final byId = {for (final row in rows) row.read<int>('id'): row};
    return [
      for (final id in ids)
        if (byId.containsKey(id)) byId[id]!,
    ];
  }

  /// The uuids one statement asks about: well under SQLite's limit on
  /// variables, which a long list would pass.
  static const _uuidsPerRead = 500;

  Future<List<QueryRow>> getTracksByUuids(List<String> uuids) async {
    if (uuids.isEmpty) return [];

    final rowsByUuid = <String, QueryRow>{};
    for (var start = 0; start < uuids.length; start += _uuidsPerRead) {
      final chunk = uuids.sublist(
        start,
        start + _uuidsPerRead < uuids.length
            ? start + _uuidsPerRead
            : uuids.length,
      );
      final placeholders = List.filled(chunk.length, '?').join(', ');
      final sql =
          'SELECT $trackSelectColumns '
          'FROM trackmetadata AS tm '
          'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
          'WHERE tm.uuid_id IN ($placeholders)';
      final rows = await customSelect(
        sql,
        variables: [for (final u in chunk) Variable.withString(u)],
        readsFrom: {trackmetadata, tracks},
      ).get();
      for (final row in rows) {
        rowsByUuid[row.read<String>('uuid_id')] = row;
      }
    }
    return [
      for (final uuid in uuids)
        if (rowsByUuid.containsKey(uuid)) rowsByUuid[uuid]!,
    ];
  }

  // ── Artist queries ────────────────────────────────────────────────────

  /// Reactive window of the first [limit] artists in display order. Re-emits on
  /// any write to the read tables, so edits/sync reflect without a refresh.
  Stream<List<QueryRow>> watchArtists({
    List<ArtistOrderParameter> orderBy = const [],
    int? limit,
    bool downloadedOnly = false,
  }) {
    final (sql, vars) = _buildArtistQuery(
      orderBy: orderBy,
      limit: limit,
      downloadedOnly: downloadedOnly,
    );
    return customSelect(
      sql,
      variables: vars,
      readsFrom: {artists, trackmetadata, tracks},
    ).watch();
  }

  (String, List<Variable>) _buildArtistQuery({
    List<ArtistOrderParameter> orderBy = const [],
    int? limit,
    bool downloadedOnly = false,
  }) {
    final vars = <Variable>[];

    var query = _artistProjection(downloadedOnly: downloadedOnly);

    final whereClauses = <String>[];

    if (downloadedOnly) {
      // Artist appears iff at least one of their tracks is downloaded. EXISTS
      // short-circuits on first hit, so this is cheaper than a COUNT.
      whereClauses.add(hasDownloadedTrack('artist_id', 'artists.id'));
    }

    if (whereClauses.isNotEmpty) {
      query += ' WHERE ${whereClauses.join(' AND ')}';
    }

    final order = orderBy.isNotEmpty
        ? orderBy
        : [
            ArtistOrderParameter(column: 'name'),
            ArtistOrderParameter(column: 'id'),
          ];
    query += ' ORDER BY ${order.map(_artistOrderTerm).join(', ')}';

    if (limit != null) {
      query += ' LIMIT ?';
      vars.add(Variable.withInt(limit));
    }

    return (query, vars);
  }

  // ── Album queries ─────────────────────────────────────────────────────

  (String, List<Variable>) _buildAlbumQuery({
    int? artistId,
    List<AlbumOrderParameter> orderBy = const [],
    int? limit,
    bool downloadedOnly = false,
  }) {
    final vars = <Variable>[];

    var sql = _albumProjection(downloadedOnly: downloadedOnly);

    final whereClauses = <String>[];

    if (artistId != null) {
      whereClauses.add('a.artist_id = ?');
      vars.add(Variable.withInt(artistId));
    }

    if (downloadedOnly) {
      whereClauses.add(hasDownloadedTrack('album_id', 'a.id'));
    }

    if (whereClauses.isNotEmpty) {
      sql += ' WHERE ${whereClauses.join(' AND ')}';
    }

    if (orderBy.isNotEmpty) {
      final terms = orderBy.map(
        (o) => _albumOrderTerm(o, _albumColRef(o.column)),
      );
      sql += ' ORDER BY ${terms.join(', ')}';
    }

    if (limit != null) {
      sql += ' LIMIT ?';
      vars.add(Variable.withInt(limit));
    }

    return (sql, vars);
  }

  Future<List<QueryRow>> getAlbums({
    int? artistId,
    List<AlbumOrderParameter> orderBy = const [],
    int? limit,
    bool downloadedOnly = false,
  }) {
    final (sql, vars) = _buildAlbumQuery(
      artistId: artistId,
      orderBy: orderBy,
      limit: limit,
      downloadedOnly: downloadedOnly,
    );
    return customSelect(
      sql,
      variables: vars,
      readsFrom: {albums, artists, trackmetadata, tracks},
    ).get();
  }

  /// Reactive window of the first [limit] albums in display order. Re-emits on
  /// any write to the read tables, so edits/sync reflect without a refresh.
  Stream<List<QueryRow>> watchAlbums({
    int? artistId,
    List<AlbumOrderParameter> orderBy = const [],
    int? limit,
    bool downloadedOnly = false,
  }) {
    final (sql, vars) = _buildAlbumQuery(
      artistId: artistId,
      orderBy: orderBy,
      limit: limit,
      downloadedOnly: downloadedOnly,
    );
    return customSelect(
      sql,
      variables: vars,
      readsFrom: {albums, artists, trackmetadata, tracks},
    ).watch();
  }

  /// Reactive row of one album with the facts of its tracks, for
  /// `AlbumSummary.fromQueryRow`; no row for an album without a track.
  Stream<List<QueryRow>> watchAlbumSummary({
    required int artistId,
    required int albumId,
  }) {
    const onDevice = 'FILTER (WHERE $usableDownloadPredicate)';
    return customSelect(
      'SELECT listed.*, facts.* FROM ('
      '${_albumProjection(downloadedOnly: false)} WHERE a.id = ?) AS listed '
      'INNER JOIN (SELECT COUNT(*) AS track_count, '
      '${_completeSum('tm.duration')} AS duration, '
      '${_sharedValue('tm.codec')} AS codec, '
      '${_sharedValue('tm.sample_rate_hz')} AS sample_rate_hz, '
      'COUNT(*) $onDevice AS downloaded_count, '
      '${_completeSum('t.file_size_bytes', onDevice)} AS downloaded_bytes, '
      '${_sharedValue('t.downloaded_quality', onDevice)} '
      'AS downloaded_quality '
      'FROM trackmetadata AS tm '
      'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
      'WHERE tm.artist_id = ? AND tm.album_id = ?) AS facts '
      'ON facts.track_count > 0',
      variables: [
        Variable.withInt(albumId),
        Variable.withInt(artistId),
        Variable.withInt(albumId),
      ],
      readsFrom: {albums, artists, trackmetadata, tracks},
    ).watch();
  }

  /// SQL aggregate: the sum of [column], NULL when a row has no value or there
  /// is no row. [filter] is the `FILTER` clause that picks the rows.
  static String _completeSum(String column, [String filter = '']) =>
      'CASE WHEN COUNT($column) $filter = COUNT(*) $filter '
      'THEN SUM($column) $filter END';

  /// SQL aggregate: the one value of [column] all rows have, NULL when a row
  /// has none or another, or there is no row. [filter] as in [_completeSum].
  static String _sharedValue(String column, [String filter = '']) =>
      'CASE WHEN COUNT($column) $filter = COUNT(*) $filter '
      'AND MIN($column) $filter = MAX($column) $filter '
      'THEN MIN($column) $filter END';

  /// The best [limitPerType] matches per requested kind, in FTS rank order.
  /// Each ranked query reads ONE row beyond the limit: the extra row is never
  /// returned, it only sets that kind's `more…` flag (more matches exist than
  /// are returned).
  Future<
    ({
      List<QueryRow> tracks,
      List<QueryRow> artists,
      List<QueryRow> albums,
      bool moreTracks,
      bool moreArtists,
      bool moreAlbums,
    })
  >
  getSearchResults(
    String query, {
    bool searchTracks = true,
    bool searchArtists = true,
    bool searchAlbums = true,
    int limitPerType = 10,
    bool downloadedOnly = false,
  }) async {
    final ftsQuery = prepareFtsQuery(query);
    if (ftsQuery.isEmpty) {
      return (
        tracks: <QueryRow>[],
        artists: <QueryRow>[],
        albums: <QueryRow>[],
        moreTracks: false,
        moreArtists: false,
        moreAlbums: false,
      );
    }

    final resultTracks = <QueryRow>[];
    final resultArtists = <QueryRow>[];
    final resultAlbums = <QueryRow>[];
    var moreTracks = false;
    var moreArtists = false;
    var moreAlbums = false;

    // When downloadedOnly, the filter is applied INSIDE the FTS query, before
    // LIMIT — otherwise a downloaded match ranked below limitPerType would be
    // dropped before we ever see it.
    final trackDownloadedFilter = downloadedOnly
        ? ' AND ${hasDownloadedTrack('rowid', 'fts_tracks.rowid')}'
        : '';
    final artistDownloadedFilter = downloadedOnly
        ? ' AND ${hasDownloadedTrack('artist_id', 'fts_artists.rowid')}'
        : '';
    final albumDownloadedFilter = downloadedOnly
        ? ' AND ${hasDownloadedTrack('album_id', 'fts_albums.rowid')}'
        : '';

    if (searchTracks) {
      final ftsRows = await customSelect(
        'SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH ?'
        '$trackDownloadedFilter ORDER BY rank, rowid LIMIT ?',
        variables: [
          Variable.withString(ftsQuery),
          Variable.withInt(limitPerType + 1),
        ],
        readsFrom: {},
      ).get();
      moreTracks = ftsRows.length > limitPerType;
      final shownRows = ftsRows.take(limitPerType).toList();
      if (shownRows.isNotEmpty) {
        final trackIds = shownRows.map((r) => r.read<int>('rowid')).toList();
        final placeholders = List.filled(trackIds.length, '?').join(', ');
        final vars = trackIds.map(Variable.withInt).toList();
        final fullRows = await customSelect(
          'SELECT $trackSelectColumns, tm.rowid AS _tm_rowid '
          'FROM trackmetadata AS tm '
          'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
          'WHERE tm.rowid IN ($placeholders)',
          variables: vars,
          readsFrom: {trackmetadata, tracks},
        ).get();
        final idOrder = {
          for (var i = 0; i < trackIds.length; i++) trackIds[i]: i,
        };
        final sorted = List<QueryRow>.from(fullRows)
          ..sort(
            (a, b) => (idOrder[a.read<int>('_tm_rowid')] ?? 999).compareTo(
              idOrder[b.read<int>('_tm_rowid')] ?? 999,
            ),
          );
        resultTracks.addAll(sorted);
      }
    }

    if (searchArtists) {
      final ftsRows = await customSelect(
        'SELECT rowid FROM fts_artists WHERE fts_artists MATCH ?'
        '$artistDownloadedFilter ORDER BY rank, rowid LIMIT ?',
        variables: [
          Variable.withString(ftsQuery),
          Variable.withInt(limitPerType + 1),
        ],
        readsFrom: {},
      ).get();
      moreArtists = ftsRows.length > limitPerType;
      final shownRows = ftsRows.take(limitPerType).toList();
      if (shownRows.isNotEmpty) {
        final artistIds = shownRows.map((r) => r.read<int>('rowid')).toList();
        resultArtists.addAll(
          await getArtistsByIds(artistIds, downloadedArtOnly: downloadedOnly),
        );
      }
    }

    if (searchAlbums) {
      final ftsRows = await customSelect(
        'SELECT rowid FROM fts_albums WHERE fts_albums MATCH ?'
        '$albumDownloadedFilter ORDER BY rank, rowid LIMIT ?',
        variables: [
          Variable.withString(ftsQuery),
          Variable.withInt(limitPerType + 1),
        ],
        readsFrom: {},
      ).get();
      moreAlbums = ftsRows.length > limitPerType;
      final shownRows = ftsRows.take(limitPerType).toList();
      if (shownRows.isNotEmpty) {
        final albumIds = shownRows.map((r) => r.read<int>('rowid')).toList();
        resultAlbums.addAll(
          await getAlbumsByIds(albumIds, downloadedArtOnly: downloadedOnly),
        );
      }
    }

    return (
      tracks: resultTracks,
      artists: resultArtists,
      albums: resultAlbums,
      moreTracks: moreTracks,
      moreArtists: moreArtists,
      moreAlbums: moreAlbums,
    );
  }
}
