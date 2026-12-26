import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/table_watch.dart';
import 'package:riverpod/riverpod.dart';

/// The unsent edits that need the person, each named for them, in the order
/// they were made.
final editIssuesProvider = StreamProvider.autoDispose<List<EditIssue>>((ref) {
  final db = ref.watch(databaseProvider);
  final issues = _EditIssues(db, ref.watch(browseRepositoryProvider));
  return watchTables(db, [
    db.pendingEdits,
    db.pendingBatchTracks,
  ], issues.read).distinct(const ListEquality<EditIssue>().equals);
});

/// How many tracks the edit of an album or artist has, and how many of them
/// are newer on the server.
typedef _Counts = ({int tracks, int changed});

/// How many of the changed tracks of a conflict are named.
const _namedChangedTracks = 5;

class _EditIssues {
  const _EditIssues(this._db, this._library);

  final AppDatabase _db;
  final BrowseRepository _library;

  Future<List<EditIssue>> read() async {
    final edits = await _edits();
    final counts = await _counts([
      for (final edit in edits)
        if (edit.batchId != null) edit.id,
    ]);
    final named = {
      for (final MapEntry(key: id, value: count) in counts.entries)
        if (count.changed > 0) id: await _firstChanged(id),
    };
    final tracks = await _tracksByUuid({
      for (final edit in edits) ?edit.uuidId,
      for (final uuids in named.values) ...uuids,
    });
    return [
      for (final edit in edits)
        _issueOf(
          edit,
          tracks,
          counts: counts[edit.id],
          named: named[edit.id] ?? const [],
        ),
    ];
  }

  Future<List<PendingEdit>> _edits() =>
      (_db.select(_db.pendingEdits)
            ..where(
              (t) =>
                  t.status.isIn(const [
                    PendingEditStatus.conflicted,
                    PendingEditStatus.rejected,
                  ]) |
                  (t.status.equals(PendingEditStatus.pending) &
                      t.rejectionReason.isNotNull()),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();

  /// The counts of each of [batches]; one without any track is left out.
  Future<Map<int, _Counts>> _counts(List<int> batches) async {
    final t = _db.pendingBatchTracks;
    final tracks = countAll();
    final changed = t.serverRevision.count();
    final query = _db.selectOnly(t)
      ..addColumns([t.editId, tracks, changed])
      ..where(t.editId.isIn(batches))
      ..groupBy([t.editId]);
    return {
      for (final row in await query.get())
        row.read(t.editId)!: (
          tracks: row.read(tracks)!,
          changed: row.read(changed)!,
        ),
    };
  }

  /// The first changed tracks of the batch [editId] by title, those that are
  /// not on this device last.
  Future<List<String>> _firstChanged(int editId) => _db
      .customSelect(
        'SELECT own.uuid_id FROM pending_batch_tracks own '
        'LEFT JOIN trackmetadata tm ON tm.uuid_id = own.uuid_id '
        'WHERE own.edit_id = ? AND own.server_revision IS NOT NULL '
        'ORDER BY tm.title IS NULL, order_text(tm.title, 0), own.uuid_id '
        'LIMIT $_namedChangedTracks',
        variables: [Variable.withInt(editId)],
        readsFrom: {_db.pendingBatchTracks, _db.trackmetadata},
      )
      .map((row) => row.read<String>('uuid_id'))
      .get();

  /// The names are a courtesy: a read that fails names the edits as those of
  /// tracks that are not on this device, and never hides one.
  Future<Map<String, TrackUI>> _tracksByUuid(Set<String> uuids) async {
    if (uuids.isEmpty) return const {};
    try {
      final tracks = await _library.getTracksByUuids([...uuids]);
      return {for (final track in tracks) track.uuidId: track};
    } catch (_) {
      return const {};
    }
  }

  static EditIssue _issueOf(
    PendingEdit edit,
    Map<String, TrackUI> tracks, {
    required _Counts? counts,
    required List<String> named,
  }) {
    final trackCount = counts?.tracks;
    final subject = edit.batchId == null
        ? editedTrack(
            track: tracks[edit.uuidId],
            originalValuesJson: edit.originalValuesJson,
          )
        : editedCollection(
            isAlbum: edit.albumId != null,
            originalValuesJson: edit.originalValuesJson,
          );
    final reason = edit.rejectionReason;
    return switch (edit.status) {
      PendingEditStatus.rejected => RejectedEdit(
        entryId: edit.id,
        name: subject.name,
        artist: subject.artist,
        trackCount: trackCount,
        reason: reason ?? 'Rejected by the server',
      ),
      PendingEditStatus.pending => UnsavedEdit(
        entryId: edit.id,
        name: subject.name,
        artist: subject.artist,
        trackCount: trackCount,
        sentence: reason!,
      ),
      _ when edit.askedMergeArtistId != null => MergeQuestion(
        entryId: edit.id,
        name: subject.name,
        trackCount: trackCount,
        renamed: ArtistScope(artistId: edit.artistId!),
        newName: edit.newArtistName!,
        question: reason!,
      ),
      _ => EditConflict(
        entryId: edit.id,
        name: subject.name,
        artist: subject.artist,
        trackCount: trackCount,
        changedCount: counts?.changed ?? 0,
        changedTracks: [
          for (final uuid in named) editedTrack(track: tracks[uuid]).name,
        ],
      ),
    };
  }
}
