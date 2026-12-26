import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/edit_outbox.dart';

/// The conflict/rejection actions of the pending-edits banner
/// (`EditController`). The rules live in the model [EditOutbox].
abstract interface class EditControls {
  Future<void> resolveKeepMine(int entryId);

  Future<void> resolveTakeServer(int entryId);

  Future<void> dismissRejected(int entryId);

  Future<void> giveUpWaiting(int entryId);
}

final editControlsProvider = Provider<EditControls>(EditController.new);

class EditController implements EditControls {
  EditController(this._ref);

  final Ref _ref;

  EditOutbox get _outbox => _ref.read(editOutboxProvider);

  @override
  Future<void> resolveKeepMine(int entryId) => _outbox.resolveKeepMine(entryId);

  @override
  Future<void> resolveTakeServer(int entryId) =>
      _outbox.resolveTakeServer(entryId);

  @override
  Future<void> dismissRejected(int entryId) => _outbox.dismissRejected(entryId);

  @override
  Future<void> giveUpWaiting(int entryId) => _outbox.giveUpWaiting(entryId);
}

/// One edit as the pending-edits sheet shows it. An
/// edit of a whole album or artist is one.
class EditIssue {
  const EditIssue({
    required this.entryId,
    required this.name,
    this.rejectionReason,
  });

  /// The outbox entry, for the sheet's actions only; never shown to a person.
  final int entryId;

  /// The name a person reads ([editTrackName], [editCollectionName]).
  final String name;

  final String? rejectionReason;
}

/// Conflicted edits for the resolution sheet, each named for a person.
final conflictedEditIssuesProvider = FutureProvider<List<EditIssue>>(
  (ref) async =>
      _issuesFor(ref, await ref.watch(conflictedEditsProvider.future)),
);

/// Rejected edits for the banner sheet, each named for a person.
final rejectedEditIssuesProvider = FutureProvider<List<EditIssue>>(
  (ref) async => _issuesFor(ref, await ref.watch(rejectedEditsProvider.future)),
);

/// The waiting edits of single tracks that can be given up.
final waitingEditIssuesProvider = FutureProvider<List<EditIssue>>(
  (ref) async =>
      _issuesFor(ref, await ref.watch(_waitingTrackEditsProvider.future)),
);

final _waitingTrackEditsProvider = StreamProvider<List<PendingEdit>>(
  (ref) => ref.watch(editOutboxProvider).watchWaitingTrackEdits(),
);

Future<List<EditIssue>> _issuesFor(Ref ref, List<PendingEdit> rows) async {
  if (rows.isEmpty) return const [];
  // The names are a courtesy; the rows are the only way to resolve an edit.
  // A failed track read names them as for a track not on this device (the
  // edit's original values, else "Unknown track") and never empties the list.
  var tracks = const <TrackUI>[];
  try {
    tracks = await ref.read(browseRepositoryProvider).getTracksByUuids([
      for (final row in rows) ?row.uuidId,
    ]);
  } catch (_) {}
  final byUuid = {for (final track in tracks) track.uuidId: track};
  return [
    for (final row in rows)
      EditIssue(
        entryId: row.id,
        name: row.batchId == null
            ? editTrackName(
                track: byUuid[row.uuidId],
                originalValuesJson: row.originalValuesJson,
              )
            : editCollectionName(
                isAlbum: row.albumId != null,
                originalValuesJson: row.originalValuesJson,
              ),
        rejectionReason: row.rejectionReason,
      ),
  ];
}
