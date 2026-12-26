part of 'database.dart';

/// What a batch made of the newer versions of its tracks.
enum BatchBuild {
  /// A tag may have changed: the person is asked.
  asks,

  /// It builds on them, and they are to be stored.
  built,

  /// This device has moved on since they were read: they are not to be stored,
  /// and the batch is sent or read again.
  outdated,
}

/// What becomes of an edit, or of the question it asks, once this device reads
/// a newer version of what it is about.
mixin _NewerVersionQueries
    on
        _$AppDatabase,
        _SearchIndex,
        _ArtistRenameQueries,
        _AlbumEditRows,
        _EditOutboxQueries,
        _MovedTrackQueries,
        _BatchEditQueries {
  /// Whether [server] is a newer version than [base] that still has every tag
  /// in [originalJson], those the edit was made on. Of an edit that writes a
  /// field this app does not compare, that is never known.
  static bool _hasNewVersionOnly(
    ClientTrackDto server, {
    required int? base,
    required String? originalJson,
    required bool tagsChanged,
    required Iterable<String> written,
  }) {
    final original = _decodeFields(originalJson ?? '{}');
    return !tagsChanged &&
        written.every(editableMetadataColumns.contains) &&
        base != null &&
        server.revision > base &&
        original.isNotEmpty &&
        SavedEdit._hasTags(server, original);
  }

  /// [entry] waits to be sent again on [server] when that changed no tag of
  /// the track. Else nothing is written, and the answer is false.
  Future<bool> buildEditOn(PendingEdit entry, ClientTrackDto server) async {
    final isUnchanged = _hasNewVersionOnly(
      server,
      base: entry.baseRevision,
      originalJson: entry.originalValuesJson,
      tagsChanged: entry.tagsChanged,
      written: entry.values.keys,
    );
    if (!isUnchanged) return false;
    await _writeEntry(
      entry.id,
      PendingEditsCompanion(
        status: const Value(PendingEditStatus.pending),
        baseRevision: Value(server.revision),
        sent: const Value(false),
        rejectionReason: const Value(null),
      ),
    );
    return true;
  }

  /// Whether [server] differs from the version [entry] was sent on in its
  /// number only, as after a write of the file alone whose answer was lost.
  /// Revisions are counted for the whole library, so only the very next number
  /// says that the track changed once. With any other, a tag may have changed
  /// and changed back, and the edit is sent again.
  Future<bool> isFileAloneRewritten(
    PendingEdit entry,
    ClientTrackDto server,
  ) async =>
      entry.values.isEmpty &&
      !entry.tagsChanged &&
      server.revision - 1 == entry.baseRevision &&
      entry._isOnlyChangeIn(server) &&
      await revisionOf(server.uuidId) == entry.baseRevision &&
      await hasAudioAndArtOf(server);

  /// Whether [server] changed no tag of its track since the version batch
  /// [entryId] has it on, which is an older one.
  Future<bool> holdsTagsBefore(int entryId, ClientTrackDto server) async {
    final track =
        await (select(pendingBatchTracks)..where(
              (t) => t.editId.equals(entryId) & t.uuidId.equals(server.uuidId),
            ))
            .getSingleOrNull();
    if (track == null) return false;
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(entryId))).getSingle();
    return _hasNewVersionOnly(
      server,
      base: track.baseRevision,
      originalJson: track.originalValuesJson,
      tagsChanged: track.tagsChanged,
      written: _decodeFields(track.valuesJson ?? entry.valuesJson).keys,
    );
  }

  /// The batch [entryId] waits to be sent again on [versions] of its tracks,
  /// when [holdsTagsBefore] each of them. Else nothing is written, and the
  /// person is to be asked.
  ///
  /// A sync can have come while they were read. When it deleted one of the
  /// tracks or brought a newer version of one, the batch only waits to be sent
  /// again. That ends: a deleted track leaves a batch that is sent anew, and
  /// another round needs another sync while the versions are read.
  Future<BatchBuild> buildBatchOn(
    int entryId,
    List<ClientTrackDto> versions,
  ) => transaction(() async {
    if (versions.isEmpty) return BatchBuild.asks;
    for (final version in versions) {
      if (await _hasMovedPast(version)) {
        await keepEditWaiting(entryId, maybeSaved: false);
        return BatchBuild.outdated;
      }
    }
    for (final version in versions) {
      if (!await holdsTagsBefore(entryId, version)) return BatchBuild.asks;
    }
    for (final ClientTrackDto(:uuidId, :revision) in versions) {
      await (update(pendingBatchTracks)
            ..where((t) => t.editId.equals(entryId) & t.uuidId.equals(uuidId)))
          .write(PendingBatchTracksCompanion(baseRevision: Value(revision)));
    }
    await keepEditWaiting(entryId, maybeSaved: false);
    return BatchBuild.built;
  });

  /// Whether this device has the track of [version] no more, or a newer one.
  Future<bool> _hasMovedPast(ClientTrackDto version) async {
    final here = await (select(
      tracks,
    )..where((t) => t.uuidId.equals(version.uuidId))).getSingleOrNull();
    return here == null || here.revision > version.revision;
  }

  /// Looks again at each rename that asks whether to merge two artists: one
  /// whose reason is gone asks no longer.
  Future<void> closeMootMergeQuestions() => transaction(() async {
    final asking =
        await (select(pendingEdits)..where(
              (t) =>
                  t.status.equals(PendingEditStatus.conflicted) &
                  t.askedMergeArtistId.isNotNull(),
            ))
            .get();
    if (asking.isEmpty) return;
    await withRowEditsLifted(() async {
      for (final entry in asking) {
        await _closeIfMoot(entry);
      }
    });
  });

  /// The rename [entry] is finished when its artist is gone and its tracks
  /// have the new name, unless it was to write their files too; what it showed
  /// on them is taken back, so they show the server's spelling. It waits to be
  /// sent when the artist it asks about does not have that name any more. With
  /// the row edits lifted.
  Future<void> _closeIfMoot(PendingEdit entry) async {
    final newName = entry.newArtistName!;
    if (entry.writeMode == EditWriteMode.dbOnly.wire &&
        await _artist(entry.artistId!) == null &&
        await _allNamed(entry.id, newName)) {
      await _takeBackOnTracks(entry.id);
      return deleteEdit(entry.id);
    }
    final merge = await artistMergeOf(
      entry.artistId!,
      newName,
      rename: entry.id,
    );
    if (merge?.into.id == entry.askedMergeArtistId) return;
    await _writeEntry(
      entry.id,
      const PendingEditsCompanion(
        status: Value(PendingEditStatus.pending),
        askedMergeArtistId: Value(null),
        rejectionReason: Value(null),
      ),
    );
  }

  /// Whether every artist field that batch [id] writes on its tracks has the
  /// name [name] on the server, as far as a sync has brought their tags.
  Future<bool> _allNamed(int id, String name) async {
    final key = tagMatchKey(name);
    return (await _tracksOfBatch(id)).every((track) {
      final tags = _decodeFields(track.originalValuesJson ?? '{}');
      final written = _decodeFields(track.valuesJson ?? '{}');
      return tags.isEmpty ||
          const ['artist', 'album_artist']
              .where(written.containsKey)
              .every((field) => tagMatchKey(tags[field] as String?) == key);
    });
  }
}
