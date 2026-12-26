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

/// A track of the edit of an album or artist that is newer on the server.
typedef _ChangedTrack = ({int editId, String uuid});

class _EditIssues {
  const _EditIssues(this._db, this._library);

  final AppDatabase _db;
  final BrowseRepository _library;

  Future<List<EditIssue>> read() async {
    final edits = await _edits();
    final batches = [
      for (final edit in edits)
        if (edit.batchId != null) edit.id,
    ];
    final trackCounts = await _trackCounts(batches);
    final changed = await _changedTracks(batches);
    final tracks = await _tracksByUuid({
      for (final edit in edits) ?edit.uuidId,
      for (final track in changed) track.uuid,
    });
    final changedOf = changed.groupListsBy((track) => track.editId);
    return [
      for (final edit in edits)
        _issueOf(
          edit,
          tracks,
          trackCount: trackCounts[edit.id],
          changed: changedOf[edit.id] ?? const [],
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

  /// How many tracks each of [batches] has; one without any is left out.
  Future<Map<int, int>> _trackCounts(List<int> batches) async {
    final t = _db.pendingBatchTracks;
    final count = countAll();
    final query = _db.selectOnly(t)
      ..addColumns([t.editId, count])
      ..where(t.editId.isIn(batches))
      ..groupBy([t.editId]);
    return {
      for (final row in await query.get())
        row.read(t.editId)!: row.read(count)!,
    };
  }

  Future<List<_ChangedTrack>> _changedTracks(List<int> batches) {
    final t = _db.pendingBatchTracks;
    final query = _db.selectOnly(t)
      ..addColumns([t.editId, t.uuidId])
      ..where(t.editId.isIn(batches) & t.serverRevision.isNotNull());
    return query
        .map((row) => (editId: row.read(t.editId)!, uuid: row.read(t.uuidId)!))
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
    Map<String, TrackUI> tracks, {
    required int? trackCount,
    required List<_ChangedTrack> changed,
  }) {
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
        changedTracks: [
          for (final track in changed)
            editedTrack(track: tracks[track.uuid]).name,
        ].sortedBy(orderText),
      ),
    };
  }
}
