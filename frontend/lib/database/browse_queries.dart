part of 'database.dart';

mixin _BrowseQueries on _$AppDatabase {
  // ── Track queries ─────────────────────────────────────────────────────

  /// The rows of [filter] as `FROM ... WHERE ...` with its variables: a track
  /// is `tm` and `t`, with [withAlbums] its album, if any, is `a`, and with a
  /// search text its match is `found` (see [_foundJoin]). [joins] are
  /// further joins, without variables.
  (String, List<Variable>) _trackRows(
    _TrackFilter filter, {
    bool withAlbums = false,
    String joins = '',
  }) {
    final _TrackFilter(:artistId, :albumId, :singlesOnly) = filter;
    if (albumId != null && artistId == null) {
      throw ArgumentError('Cannot filter by album without artist');
    }

    var from =
        'FROM trackmetadata AS tm '
        'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id$joins';
    final vars = <Variable>[];
    final whereClauses = <String>[];

    if (withAlbums || singlesOnly) {
      from += ' LEFT JOIN albums AS a ON tm.album_id = a.id';
    }
    final ftsQuery = prepareFtsQuery(filter.text);
    if (ftsQuery.isNotEmpty) {
      from += _foundJoin('fts_tracks', 'tm.rowid');
      vars.add(Variable.withString(ftsQuery));
    }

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
    if (_filterPredicate(filter.filter) case final predicate?) {
      whereClauses.add(predicate);
    }
    if (singlesOnly) whereClauses.add(singleGroupingPredicate);

    if (whereClauses.isNotEmpty) {
      from += ' WHERE ${whereClauses.join(' AND ')}';
    }
    return (from, vars);
  }

  /// The tracks [filter] keeps, in [orderBy] order: after [offset], at most
  /// [limit] (null: all the rest). With [albumOrder] they come album by album
  /// in that order, each album in [orderBy] order; a track on another artist's
  /// album follows, then one on no album.
  Selectable<QueryRow> _selectTracks(
    _TrackFilter filter, {
    String columns = trackSelectColumns,
    List<AlbumOrderParameter> albumOrder = const [],
    List<OrderParameter> orderBy = const [],
    int? limit,
    int offset = 0,
  }) {
    final byPlayed = orderBy.any((o) => o.column == 'last_played_at');
    final (rows, vars) = _trackRows(
      filter,
      withAlbums: albumOrder.isNotEmpty,
      joins: byPlayed ? _playedJoin('uuid_id', 'tm.uuid_id') : '',
    );
    var sql = 'SELECT $columns $rows';

    final terms = _trackOrderTerms(albumOrder, orderBy);
    if (terms.isNotEmpty) sql += ' ORDER BY ${terms.join(', ')}';

    if (limit != null || offset > 0) {
      sql += ' LIMIT ? OFFSET ?';
      vars.addAll(_pageVariables(limit, offset));
    }

    return customSelect(
      sql,
      variables: vars,
      readsFrom: {
        trackmetadata,
        tracks,
        if (albumOrder.isNotEmpty || filter.singlesOnly) albums,
        if (byPlayed) historyEvents,
      },
    );
  }

  Future<List<QueryRow>> getTracks({
    List<SearchParameter> searchParams = const [],
    List<AlbumOrderParameter> albumOrder = const [],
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
      filter: LibraryFilter.ofDownloadedOnly(downloadedOnly),
    );
    return _selectTracks(
      filter,
      albumOrder: albumOrder,
      orderBy: orderBy,
      limit: limit,
    ).get();
  }

  /// Reactive window of the first [limit] tracks in display order. Re-emits on
  /// any write to the read tables, so edits/sync reflect without a refresh.
  Stream<List<QueryRow>> watchTracks({
    List<OrderParameter> orderBy = const [],
    int? artistId,
    int? albumId,
    int? limit,
    bool downloadedOnly = false,
  }) {
    final filter = _TrackFilter(
      artistId: artistId,
      albumId: albumId,
      filter: LibraryFilter.ofDownloadedOnly(downloadedOnly),
    );
    return _selectTracks(filter, orderBy: orderBy, limit: limit).watch();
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

  // ── Library lists ─────────────────────────────────────────────────────

  /// Reactive page of a list of tracks or singles; [albumOrder] and [orderBy]
  /// as in [_selectTracks].
  Stream<List<QueryRow>> watchTrackList(
    ListQuery query, {
    List<AlbumOrderParameter> albumOrder = const [],
    required List<OrderParameter> orderBy,
    int? limit,
    int offset = 0,
  }) {
    return _selectTracks(
      _TrackFilter.of(query),
      albumOrder: albumOrder,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    ).watch();
  }

  /// A page of a list of albums. [withAddedAt] adds the column `added_at` (see
  /// [_newestJoin]) in an order that does not need it; with [idsOnly] a row is
  /// the `id` alone.
  Selectable<QueryRow> selectAlbumList(
    ListQuery query, {
    required List<AlbumOrderParameter> orderBy,
    bool withAddedAt = false,
    bool idsOnly = false,
    int? limit,
    int offset = 0,
  }) {
    return _selectParents(
      query,
      _albumProjection(
        downloadedOnly: query.filter == LibraryFilter.downloaded,
      ),
      idsOnly: idsOnly,
      orderColumns: {
        for (final o in orderBy) o.column,
        if (withAddedAt) 'added_at',
      },
      orderBy: [for (final o in orderBy) _albumOrderTerm(o, '"${o.column}"')],
      limit: limit,
      offset: offset,
    );
  }

  /// The artists' form of [selectAlbumList].
  Selectable<QueryRow> selectArtistList(
    ListQuery query, {
    required List<ArtistOrderParameter> orderBy,
    bool withAddedAt = false,
    bool idsOnly = false,
    int? limit,
    int offset = 0,
  }) {
    return _selectParents(
      query,
      _artistProjection(
        downloadedOnly: query.filter == LibraryFilter.downloaded,
      ),
      idsOnly: idsOnly,
      orderColumns: {
        for (final o in orderBy) o.column,
        if (withAddedAt) 'added_at',
      },
      orderBy: [...orderBy.map(_artistOrderTerm)],
      limit: limit,
      offset: offset,
    );
  }

  /// The [projection] rows of [query], with what [orderColumns] need joined.
  Selectable<QueryRow> _selectParents(
    ListQuery query,
    String projection, {
    required bool idsOnly,
    required Set<String> orderColumns,
    required List<String> orderBy,
    required int? limit,
    required int offset,
  }) {
    final column = _parentOf(query.kind).trackColumn;
    final withAddedAt = orderColumns.contains('added_at');
    final byPlayed = orderColumns.contains('last_played_at');
    final (rows, vars) = _parentRows(
      query,
      '($projection)',
      joins: [
        if (withAddedAt) _newestJoin(column, 'a.id'),
        if (byPlayed) _playedJoin(column, 'a.id'),
      ].join(),
    );
    final columns = idsOnly
        ? 'a.id'
        : 'a.*${withAddedAt ? ', newest.added_at' : ''}';
    return customSelect(
      'SELECT $columns $rows '
      'ORDER BY ${orderBy.join(', ')} LIMIT ? OFFSET ?',
      variables: [...vars, ..._pageVariables(limit, offset)],
      readsFrom: {
        albums,
        artists,
        trackmetadata,
        tracks,
        if (byPlayed) historyEvents,
      },
    );
  }

  /// The rows of a list of albums or artists as `FROM ... WHERE ...` with its
  /// variables. [source] is the table or a projection of it, aliased `a`;
  /// [joins] are further joins, without variables.
  (String, List<Variable>) _parentRows(
    ListQuery query,
    String source, {
    String joins = '',
  }) {
    final parent = _parentOf(query.kind);
    var from = 'FROM $source AS a$joins';
    final vars = <Variable>[];
    final whereClauses = [_hasTrack(parent.trackColumn, 'a.id', query.filter)];

    final ftsQuery = prepareFtsQuery(query.searchText);
    if (ftsQuery.isNotEmpty) {
      from += _foundJoin(parent.index, 'a.id');
      vars.add(Variable.withString(ftsQuery));
    }
    if (query.artistId case final artistId?) {
      whereClauses.add('a.${parent.artistColumn} = ?');
      vars.add(Variable.withInt(artistId));
    }
    if (query.kind == MediaKind.albums) {
      whereClauses.add('NOT $singleGroupingPredicate');
    }
    return ('$from WHERE ${whereClauses.join(' AND ')}', vars);
  }

  static ({String table, String index, String trackColumn, String artistColumn})
  _parentOf(MediaKind kind) => switch (kind) {
    MediaKind.artists => (
      table: 'artists',
      index: 'fts_artists',
      trackColumn: 'artist_id',
      artistColumn: 'id',
    ),
    MediaKind.albums => (
      table: 'albums',
      index: 'fts_albums',
      trackColumn: 'album_id',
      artistColumn: 'artist_id',
    ),
    MediaKind.singles ||
    MediaKind.tracks => throw ArgumentError.value(kind, 'kind'),
  };

  /// The rows of the whole list of [query], of any kind, as [_trackRows] and
  /// [_parentRows] give them.
  (String, List<Variable>) _listRows(ListQuery query) => switch (query.kind) {
    MediaKind.singles || MediaKind.tracks => _trackRows(_TrackFilter.of(query)),
    MediaKind.artists ||
    MediaKind.albums => _parentRows(query, _parentOf(query.kind).table),
  };

  /// Reactive number of rows of the whole list of [query].
  Stream<int> watchListCount(ListQuery query) {
    final (rows, vars) = _listRows(query);
    return customSelect(
      'SELECT COUNT(*) AS n $rows',
      variables: vars,
      readsFrom: {albums, artists, trackmetadata, tracks},
    ).watchSingle().map((row) => row.read<int>('n'));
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

  /// The ids one statement asks about: well under SQLite's limit on
  /// variables, which a long list would pass.
  static const _idsPerRead = 500;

  Future<List<QueryRow>> getTracksByUuids(List<String> uuids) async {
    if (uuids.isEmpty) return [];

    final rowsByUuid = <String, QueryRow>{};
    for (final chunk in uuids.slices(_idsPerRead)) {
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

  /// Reactive rows of the facts of [artistIds], for `ArtistFacts.fromQueryRow`,
  /// each with the artist's `id`; no row for an id without an artist. The
  /// albums and tracks are those of the lists of [_parentRows] and
  /// [_trackRows]. `cover_1` to `cover_[maxCovers]` are the covers of the
  /// first albums in [albumOrder]. The ids are one variable, a JSON list: a
  /// long list would pass SQLite's limit on variables.
  Stream<List<QueryRow>> watchArtistFacts(
    Iterable<int> artistIds, {
    required List<AlbumOrderParameter> albumOrder,
    required int maxCovers,
    bool downloadedOnly = false,
  }) {
    final filter = LibraryFilter.ofDownloadedOnly(downloadedOnly);
    final (albumRows, albumVars) = _parentRows(
      ListQuery(kind: MediaKind.albums, filter: filter),
      'albums',
      joins: ' INNER JOIN asked ON asked.id = a.artist_id',
    );
    final (trackRows, trackVars) = _trackRows(
      _TrackFilter(filter: filter),
      withAlbums: true,
      joins: ' INNER JOIN asked ON asked.id = tm.artist_id',
    );
    final order = [
      for (final o in albumOrder) _albumOrderTerm(o, _albumColRef(o.column)),
    ].join(', ');
    final cover = _coverArtSubquery(
      'album_id',
      'placed.id',
      downloadedOnly: downloadedOnly,
    );
    final places = [for (var n = 1; n <= maxCovers; n++) n];
    return customSelect(
      'WITH asked AS (SELECT DISTINCT value AS id FROM json_each(?)), '
      'placed AS (SELECT a.id, a.artist_id, ROW_NUMBER() OVER '
      '(PARTITION BY a.artist_id ORDER BY $order) AS place $albumRows), '
      'covered AS (SELECT artist_id, place, '
      'CASE WHEN place <= $maxCovers THEN ($cover) END AS cover_art_id '
      'FROM placed), '
      'own_albums AS (SELECT artist_id, COUNT(*) AS album_count, '
      '${places.map((n) => 'MAX(cover_art_id) FILTER (WHERE place = $n) '
          'AS cover_$n').join(', ')} '
      'FROM covered GROUP BY artist_id), '
      'own_tracks AS (SELECT tm.artist_id, COUNT(*) AS track_count, '
      'COUNT(*) FILTER (WHERE $singleGroupingPredicate) AS single_count, '
      '${_completeSum('tm.duration')} AS duration '
      '$trackRows GROUP BY tm.artist_id) '
      'SELECT artists.id, '
      'COALESCE(own_albums.album_count, 0) AS album_count, '
      'COALESCE(own_tracks.single_count, 0) AS single_count, '
      'COALESCE(own_tracks.track_count, 0) AS track_count, '
      'CASE WHEN own_tracks.track_count IS NULL THEN 0.0 '
      'ELSE own_tracks.duration END AS duration, '
      '${places.map((n) => 'own_albums.cover_$n').join(', ')} '
      'FROM asked INNER JOIN artists ON artists.id = asked.id '
      'LEFT JOIN own_albums ON own_albums.artist_id = artists.id '
      'LEFT JOIN own_tracks ON own_tracks.artist_id = artists.id',
      variables: [
        Variable.withString(jsonEncode([...artistIds])),
        ...albumVars,
        ...trackVars,
      ],
      readsFrom: {albums, artists, trackmetadata, tracks},
    ).watch();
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

  /// Reactive rows of the file facts of [albumIds], for
  /// `AlbumFileFacts.fromQueryRow`, each with the album's `id`; no row for an
  /// album without a track of its own artist. The ids are one variable, as in
  /// [watchArtistFacts].
  Stream<List<QueryRow>> watchAlbumFileFacts(Iterable<int> albumIds) {
    return customSelect(
      'WITH asked AS (SELECT DISTINCT value AS id FROM json_each(?)) '
      'SELECT a.id, ${_sharedValue('tm.codec')} AS codec, '
      '${_completeSum('t.master_size_bytes')} AS master_size_bytes '
      'FROM asked INNER JOIN albums AS a ON a.id = asked.id '
      'INNER JOIN trackmetadata AS tm '
      'ON tm.artist_id = a.artist_id AND tm.album_id = a.id '
      'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id '
      'GROUP BY a.id',
      variables: [
        Variable.withString(jsonEncode([...albumIds])),
      ],
      readsFrom: {albums, trackmetadata, tracks},
    ).watch();
  }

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
