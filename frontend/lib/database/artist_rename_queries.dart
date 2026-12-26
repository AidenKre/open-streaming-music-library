part of 'database.dart';

/// The merge that a new name of an artist is: the other artist who has the
/// name, and the albums that get another one, in the order of their ids.
typedef ArtistMerge = ({Artist into, List<RenamedAlbum> renamedAlbums});

/// Giving an artist another name: what it changes, decided as the server
/// decides it, and the rows of artists, albums and tracks that a queued one
/// shows on.
mixin _ArtistRenameQueries on _$AppDatabase, _SearchIndex {
  Future<Artist?> _artist(int id) =>
      (select(artists)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// The artists whose name has this [tagMatchKey], in the order of their ids.
  Future<List<Artist>> _artistsNamed(String key) async {
    final byId = select(artists)..orderBy([(t) => OrderingTerm.asc(t.id)]);
    return [
      for (final artist in await byId.get())
        if (tagMatchKey(artist.name) == key) artist,
    ];
  }

  /// Null when artist [artistId] keeps its rows and gets the name [newName]: no
  /// other artist has it, or it is the artist's own in other letter case. Of
  /// several artists with the name, the one with the lowest id.
  Future<ArtistMerge?> artistMergeOf(int artistId, String newName) async {
    final key = tagMatchKey(newName);
    final artist = await _artist(artistId);
    if (key == null || artist == null || tagMatchKey(artist.name) == key) {
      return null;
    }
    final into = (await _artistsNamed(key)).firstOrNull;
    if (into == null) return null;
    // An album's row can keep an older spelling than its tracks, whose last
    // saved one the server takes. A track moved elsewhere does not count.
    final renamed =
        await customSelect(
          'SELECT a.id, COALESCE((SELECT tm.album FROM trackmetadata tm '
          'JOIN tracks t ON t.uuid_id = tm.uuid_id WHERE tm.album_id = a.id '
          'AND lower(trim(tm.album)) = a.name_lower '
          'ORDER BY t.revision DESC LIMIT 1), a.name) AS name FROM albums a '
          'WHERE a.artist_id = ? AND a.is_single_grouping = 0 '
          'AND EXISTS (SELECT 1 FROM albums b '
          'WHERE b.name_lower = a.name_lower '
          'AND b.artist_id = ? AND b.is_single_grouping = 0) '
          'ORDER BY a.id',
          variables: [Variable.withInt(artistId), Variable.withInt(into.id)],
          readsFrom: {albums, tracks, trackmetadata},
        ).map((row) {
          final name = row.read<String>('name').trim();
          return RenamedAlbum(
            albumId: row.read<int>('id'),
            oldName: name,
            newName: '$name (${savedName(artist.name)})',
          );
        }).get();
    return (into: into, renamedAlbums: renamed);
  }

  /// The tracks, by uuid, with the name of artist [artistId] as Artist or
  /// Album artist, whichever artist they are listed under, but not under
  /// another one of the same name: there the tags name that one.
  Future<List<BatchEditTrack>> tracksNamingArtist(int artistId) async {
    final key = tagMatchKey((await _artist(artistId))?.name);
    if (key == null) return const [];
    final tags = await customSelect(
      'SELECT artist AS tag FROM trackmetadata WHERE artist IS NOT NULL UNION '
      'SELECT album_artist FROM trackmetadata WHERE album_artist IS NOT NULL',
      readsFrom: {trackmetadata},
    ).map((row) => row.read<String>('tag')).get();
    final spellings = [
      for (final tag in tags)
        if (tagMatchKey(tag) == key) tag,
    ];
    final namesakes = [
      for (final other in await _artistsNamed(key))
        if (other.id != artistId) other.id,
    ];
    return customSelect(
          'SELECT t.uuid_id, t.revision FROM tracks t '
          'JOIN trackmetadata tm ON tm.uuid_id = t.uuid_id '
          'WHERE (tm.artist IN (SELECT value FROM json_each(?1)) '
          'OR tm.album_artist IN (SELECT value FROM json_each(?1))) '
          'AND (tm.artist_id IS NULL '
          'OR tm.artist_id NOT IN (SELECT value FROM json_each(?2))) '
          'ORDER BY t.uuid_id',
          variables: [
            Variable.withString(jsonEncode(spellings)),
            Variable.withString(jsonEncode(namesakes)),
          ],
          readsFrom: {tracks, trackmetadata},
        )
        .map(
          (row) => BatchEditTrack(
            uuidId: row.read<String>('uuid_id'),
            baseRevision: row.read<int>('revision'),
          ),
        )
        .get();
  }

  /// The albums and singles listed under artist [artistId], and the tracks
  /// under that one and [intoId] together.
  Future<({int albums, int singles, int tracksOfBoth})> countArtistMerge(
    int artistId,
    int intoId,
  ) =>
      customSelect(
            'SELECT COUNT(DISTINCT a.id) FILTER (WHERE tm.artist_id = ?1 '
            'AND NOT $singleGroupingPredicate) AS album_count, '
            'COUNT(*) FILTER (WHERE tm.artist_id = ?1 '
            'AND $singleGroupingPredicate) AS single_count, '
            'COUNT(*) AS track_count FROM trackmetadata tm '
            'LEFT JOIN albums a ON a.id = tm.album_id '
            'WHERE tm.artist_id IN (?1, ?2)',
            variables: [Variable.withInt(artistId), Variable.withInt(intoId)],
            readsFrom: {trackmetadata, albums},
          )
          .map(
            (row) => (
              albums: row.read<int>('album_count'),
              singles: row.read<int>('single_count'),
              tracksOfBoth: row.read<int>('track_count'),
            ),
          )
          .getSingle();

  /// What giving artist [artistId] the name [newName] writes on each track of
  /// [shown], which holds their editable columns by uuid. Null when this
  /// device does not have the artist.
  Future<Map<String, Map<String, Object?>>?> _renameValues(
    int artistId,
    String newName,
    Map<String, Map<String, Object?>> shown,
  ) async {
    final artist = await _artist(artistId);
    if (artist == null) return null;
    final key = tagMatchKey(artist.name);
    final merge = await artistMergeOf(artistId, newName);
    final name = savedName(merge?.into.name ?? newName);
    final albumNames = <String, String>{
      for (final album in merge?.renamedAlbums ?? const <RenamedAlbum>[])
        for (final track in await (select(
          trackmetadata,
        )..where((t) => t.albumId.equals(album.albumId))).get())
          track.uuidId: album.newName,
    };
    return {
      for (final MapEntry(key: uuid, value: tags) in shown.entries)
        uuid: {
          for (final field in const ['artist', 'album_artist'])
            if (tagMatchKey(tags[field] as String?) == key) field: name,
          'album': ?albumNames[uuid],
        },
    };
  }

  /// Gives the artist of [edit] its new name on its own row, or moves all that
  /// is listed under it to the artist the person agreed to merge it with, and
  /// keeps with the edit what was there. Returns false, with nothing written,
  /// when the artist is gone, when another artist has the name who the person
  /// has not agreed to, or when the name an album would get is taken: the
  /// server refuses that merge.
  Future<bool> _showRename(PendingEdit edit) async {
    final artist = await _artist(edit.artistId!);
    if (artist == null) return false;
    final merge = await artistMergeOf(artist.id, edit.newArtistName!);
    if (merge != null &&
        (merge.into.id != edit.agreedMergeArtistId ||
            await _takesAlbumName(merge, artist.id))) {
      return false;
    }
    final moved = merge == null ? null : await _listedUnder(artist.id);
    await (update(pendingEdits)..where((t) => t.id.equals(edit.id))).write(
      PendingEditsCompanion(
        onOwnRow: const Value(true),
        originalValuesJson: Value(
          jsonEncode({'artist': artist.name, 'merged': ?moved}),
        ),
      ),
    );
    if (merge == null) {
      await _putArtist(artist.id, savedName(edit.newArtistName)!);
    } else {
      await _moveTo(merge, artist.id, moved!);
    }
    return true;
  }

  /// Whether the rows show [edit] now, as the merge of two artists.
  bool _showsMerge(PendingEdit edit) =>
      edit.onOwnRow &&
      _decodeFields(edit.originalValuesJson!)['merged'] != null;

  Future<bool> _liftRename(PendingEdit edit) async {
    if (!edit.onOwnRow) return false;
    await (update(pendingEdits)..where((t) => t.id.equals(edit.id))).write(
      const PendingEditsCompanion(onOwnRow: Value(false)),
    );
    final id = edit.artistId!;
    final before = _decodeFields(edit.originalValuesJson!);
    final merged = (before['merged'] as List?)?.cast<Map<String, dynamic>>();
    // What a sync has deleted meanwhile does not come back.
    var left = merged == null && await _artist(id) != null;
    for (final album in merged ?? const <Map<String, dynamic>>[]) {
      final albumId = album['id'] as int?;
      if (await _putTracks(album['tracks'] as String, id, albumId) == 0) {
        continue;
      }
      left = true;
      if (albumId != null) {
        await _putAlbum(
          album,
          artistId: album['artist_id'] as int,
          name: album['name'] as String?,
        );
      }
    }
    if (left) await _putArtist(id, before['artist']! as String);
    return true;
  }

  /// Every album with tracks listed under an artist, each with the uuids of
  /// those as a JSON list. The id is null for tracks that are on no album. Its
  /// own artist is another one while a sync has brought only some of the tracks
  /// that moved there.
  Future<List<Map<String, Object?>>> _listedUnder(int artistId) => customSelect(
    'SELECT a.id, a.name, a.artist_id, a.year, a.is_single_grouping, '
    'json_group_array(tm.uuid_id) AS tracks FROM trackmetadata tm '
    'LEFT JOIN albums a ON a.id = tm.album_id '
    'WHERE tm.artist_id = ? GROUP BY a.id',
    variables: [Variable.withInt(artistId)],
    readsFrom: {trackmetadata, albums},
  ).map((row) => row.data).get();

  Future<bool> _takesAlbumName(ArtistMerge merge, int artistId) async {
    final taken = await customSelect(
      'SELECT 1 FROM albums WHERE artist_id IN (?, ?) AND name_lower IN '
      '(SELECT lower(value) FROM json_each(?)) LIMIT 1',
      variables: [
        Variable.withInt(artistId),
        Variable.withInt(merge.into.id),
        Variable.withString(
          jsonEncode([for (final album in merge.renamedAlbums) album.newName]),
        ),
      ],
      readsFrom: {albums},
    ).getSingleOrNull();
    return taken != null;
  }

  /// Every album keeps its id, but the singles of a year join those the other
  /// artist has of that year, in the row with the lowest id. A row that is the
  /// other artist's already stays: tracks of both are in it.
  Future<void> _moveTo(
    ArtistMerge merge,
    int artistId,
    List<Map<String, Object?>> moved,
  ) async {
    final into = merge.into.id;
    final names = {
      for (final album in merge.renamedAlbums) album.albumId: album.newName,
    };
    final singles = {
      for (final album
          in await (select(albums)
                ..where(
                  (t) =>
                      t.artistId.equals(into) & t.isSingleGrouping.equals(true),
                )
                ..orderBy([(t) => OrderingTerm.desc(t.id)]))
              .get())
        album.year: album.id,
    };
    for (final album in moved) {
      final id = album['id'] as int?;
      final joined =
          album['is_single_grouping'] == 1 && album['artist_id'] != into
          ? singles[album['year']]
          : null;
      await _putTracks(album['tracks']! as String, into, joined ?? id);
      if (joined != null) {
        await (delete(albums)..where((t) => t.id.equals(id!))).go();
      } else if (id != null) {
        final name = names[id] ?? album['name'] as String?;
        await _putAlbum(album, artistId: into, name: name);
      }
    }
    await (delete(artists)..where((t) => t.id.equals(artistId))).go();
  }

  /// Lists the tracks [uuids], a JSON list, under an artist and an album.
  /// Returns how many of them this device has.
  Future<int> _putTracks(String uuids, int artistId, int? albumId) =>
      customUpdate(
        'UPDATE trackmetadata SET artist_id = ?, album_id = ? '
        'WHERE uuid_id IN (SELECT value FROM json_each(?))',
        variables: [
          Variable.withInt(artistId),
          Variable(albumId),
          Variable.withString(uuids),
        ],
        updates: {trackmetadata},
        updateKind: UpdateKind.update,
      );

  /// Writes the row of [album], one of [_listedUnder].
  Future<void> _putAlbum(
    Map<String, Object?> album, {
    required int artistId,
    required String? name,
  }) => into(albums).insert(
    AlbumsCompanion.insert(
      id: Value(album['id']! as int),
      name: Value(name),
      artistId: artistId,
      year: Value(album['year'] as int?),
      isSingleGrouping: Value(album['is_single_grouping'] == 1),
    ),
    mode: InsertMode.insertOrReplace,
  );

  Future<void> _putArtist(int id, String name) => into(artists).insert(
    ArtistsCompanion(id: Value(id), name: Value(name)),
    mode: InsertMode.insertOrReplace,
  );
}
