part of 'database.dart';

/// The tracks a library list stands for, as uuids: its rows, or for artists
/// and albums the tracks of each.
mixin _ListTrackQueries on _$AppDatabase, _BrowseQueries {
  /// The uuids of a whole list of tracks or singles; [albumOrder] and
  /// [orderBy] as in [_selectTracks].
  Future<List<String>> getListTrackUuids(
    ListQuery query, {
    List<AlbumOrderParameter> albumOrder = const [],
    required List<OrderParameter> orderBy,
  }) async {
    final rows = await _selectTracks(
      _TrackFilter.of(query),
      columns: 'tm.uuid_id',
      albumOrder: albumOrder,
      orderBy: orderBy,
    ).get();
    return [for (final row in rows) row.read<String>('uuid_id')];
  }

  /// The uuids of the tracks of each of [artistIds] that all [filters] keep, in
  /// [albumOrder] and [orderBy] as in [_selectTracks]; an artist without one is
  /// left out.
  Future<Map<int, List<String>>> getTrackUuidsByArtist(
    List<int> artistIds, {
    required List<AlbumOrderParameter> albumOrder,
    required List<OrderParameter> orderBy,
    required Set<LibraryFilter> filters,
  }) => _trackUuidsBy(
    'artist_id',
    artistIds,
    albumsJoin: 'LEFT JOIN albums AS a ON tm.album_id = a.id',
    order: _trackOrderTerms(albumOrder, orderBy),
    filters: filters,
  );

  /// The uuids of the tracks of each of [albumIds] that all [filters] keep and
  /// that are by the album's own artist, in [orderBy] order; an album without
  /// one is left out.
  Future<Map<int, List<String>>> getTrackUuidsByAlbum(
    List<int> albumIds, {
    required List<OrderParameter> orderBy,
    required Set<LibraryFilter> filters,
  }) => _trackUuidsBy(
    'album_id',
    albumIds,
    albumsJoin: _ownAlbumJoin,
    order: _trackOrderTerms(const [], orderBy),
    filters: filters,
  );

  Future<Map<int, List<String>>> _trackUuidsBy(
    String ownerColumn,
    List<int> ids, {
    required String albumsJoin,
    required List<String> order,
    required Set<LibraryFilter> filters,
  }) async {
    final kept = [
      for (final predicate in _filterPredicates(filters)) ' AND $predicate',
    ].join();
    final uuids = <int, List<String>>{};
    for (final chunk in ids.slices(_BrowseQueries._idsPerRead)) {
      final placeholders = List.filled(chunk.length, '?').join(', ');
      final rows = await customSelect(
        'SELECT tm.$ownerColumn AS owner, tm.uuid_id '
        'FROM trackmetadata AS tm '
        'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id $albumsJoin '
        'WHERE tm.$ownerColumn IN ($placeholders)$kept '
        'ORDER BY ${order.join(', ')}',
        variables: [for (final id in chunk) Variable.withInt(id)],
        readsFrom: {trackmetadata, tracks, albums},
      ).get();
      for (final row in rows) {
        (uuids[row.read<int>('owner')] ??= []).add(row.read<String>('uuid_id'));
      }
    }
    return uuids;
  }

  static const _ownAlbumJoin =
      'INNER JOIN albums AS a '
      'ON tm.album_id = a.id AND tm.artist_id = a.artist_id';

  /// Whether [filter] keeps any track of [artistIds], of [albumIds] as in
  /// [getTrackUuidsByAlbum], or of [uuids]. The ids are one variable each, a
  /// JSON list.
  Future<bool> hasTrackAmong({
    required List<int> artistIds,
    required List<int> albumIds,
    required List<String> uuids,
    required LibraryFilter filter,
  }) async {
    String anyWith(String column, {String join = ''}) => [
      'EXISTS (SELECT 1 FROM trackmetadata AS tm',
      'INNER JOIN tracks AS t ON tm.uuid_id = t.uuid_id $join',
      'WHERE tm.$column IN (SELECT value FROM json_each(?))',
      for (final predicate in _filterPredicates({filter})) 'AND $predicate',
      ')',
    ].join(' ');
    final row = await customSelect(
      'SELECT ${anyWith('artist_id')} '
      'OR ${anyWith('album_id', join: _ownAlbumJoin)} '
      'OR ${anyWith('uuid_id')} AS has_track',
      variables: [
        for (final keys in [artistIds, albumIds, uuids])
          Variable.withString(jsonEncode(keys)),
      ],
      readsFrom: {trackmetadata, tracks, albums},
    ).getSingle();
    return row.read<bool>('has_track');
  }

  /// Those of [uuids] whose tracks have a usable file.
  Future<Set<String>> getDownloadedUuids(List<String> uuids) async {
    final downloaded = <String>{};
    for (final chunk in uuids.slices(_BrowseQueries._idsPerRead)) {
      final placeholders = List.filled(chunk.length, '?').join(', ');
      final rows = await customSelect(
        'SELECT t.uuid_id FROM tracks AS t '
        'WHERE t.uuid_id IN ($placeholders) AND $usableDownloadPredicate',
        variables: [for (final uuid in chunk) Variable.withString(uuid)],
        readsFrom: {tracks},
      ).get();
      downloaded.addAll([for (final row in rows) row.read<String>('uuid_id')]);
    }
    return downloaded;
  }

  /// What the list of [query] has to play, live.
  Stream<TracksInList> watchTracksInList(ListQuery query) {
    final (rows, vars) = _listRows(query);
    final (downloadedRows, downloadedVars) = _listRows(query.onlyDownloaded);
    return customSelect(
      'SELECT EXISTS (SELECT 1 $rows) AS has_track, '
      'EXISTS (SELECT 1 $downloadedRows) AS has_download',
      variables: [...vars, ...downloadedVars],
      readsFrom: {albums, artists, trackmetadata, tracks},
    ).watchSingle().map(
      (row) => (
        any: row.read<bool>('has_track'),
        downloaded: row.read<bool>('has_download'),
      ),
    );
  }
}
