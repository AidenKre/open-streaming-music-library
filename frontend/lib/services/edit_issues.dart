import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/order_text.dart';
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

/// A track of the edit of an album or artist.
typedef _BatchTrack = ({int editId, String uuid, bool isNewerOnServer});

class _EditIssues {
  const _EditIssues(this._db, this._library);

  final AppDatabase _db;
  final BrowseRepository _library;

  Future<List<EditIssue>> read() async {
    final (edits, batchTracks) = await _db.transaction(() async {
      final edits = await _edits();
      return (edits, edits.isEmpty ? <_BatchTrack>[] : await _batchTracks());
    });
    final tracks = await _tracksByUuid({
      for (final edit in edits) ?edit.uuidId,
      for (final track in batchTracks)
        if (track.isNewerOnServer) track.uuid,
    });
    final tracksOf = batchTracks.groupListsBy((track) => track.editId);
    return [
      for (final edit in edits)
        _issueOf(edit, tracksOf[edit.id] ?? const [], tracks),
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

  Future<List<_BatchTrack>> _batchTracks() {
    final t = _db.pendingBatchTracks;
    final query = _db.selectOnly(t)
      ..addColumns([t.editId, t.uuidId, t.serverRevision]);
    return query
        .map(
          (row) => (
            editId: row.read(t.editId)!,
            uuid: row.read(t.uuidId)!,
            isNewerOnServer: row.read(t.serverRevision) != null,
          ),
        )
        .get();
  }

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
    List<_BatchTrack> batchTracks,
    Map<String, TrackUI> tracks,
  ) {
    final subject = edit.batchId == null
        ? editedTrack(
            track: tracks[edit.uuidId],
            originalValuesJson: edit.originalValuesJson,
          )
        : editedCollection(
            isAlbum: edit.albumId != null,
            originalValuesJson: edit.originalValuesJson,
          );
    final trackCount = batchTracks.isEmpty ? null : batchTracks.length;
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
        changedTracks: _changedTracks(batchTracks, tracks),
      ),
    };
  }

  static List<String> _changedTracks(
    List<_BatchTrack> batchTracks,
    Map<String, TrackUI> tracks,
  ) => [
    for (final track in batchTracks)
      if (track.isNewerOnServer) editedTrack(track: tracks[track.uuid]).name,
  ].sortedBy(orderText);
}
