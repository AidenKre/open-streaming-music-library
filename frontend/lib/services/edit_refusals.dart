import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart'
    show collectionGoneRejectionReason, trackGoneRejectionReason;
import 'package:frontend/models/library_scope.dart';

/// The server knows nothing of a batch that was asked about, as after its
/// library was restored. The batch is sent again.
const _unknownBatch = 'batch_edit_not_found';

/// Whether [e] is the music server's own word that it does not know a batch.
bool isUnknownBatch(ApiException e) =>
    e.servedBy != null && e.errorCode == _unknownBatch;

/// What an error answer of the server means for the queued edit it is about.
sealed class EditRefusal {
  const EditRefusal();
}

/// The server never accepts this edit, for [reason].
class EditRejected extends EditRefusal {
  const EditRejected(this.reason);

  /// What the person reads.
  final String reason;
}

/// The server does not have the track, album or artist of the edit, or one of
/// the tracks a batch lists.
final class EditTargetGone extends EditRejected {
  const EditTargetGone(super.reason);
}

/// The server has a newer version of what the edit changes.
final class EditInConflict extends EditRefusal {
  const EditInConflict();
}

/// The new name of an artist belongs to another one, and the person has not
/// agreed to merge the two.
final class EditWouldMerge extends EditRefusal {
  const EditWouldMerge();
}

/// The answer settles nothing, and the same edit may be accepted later.
final class EditWaits extends EditRefusal {
  const EditWaits(this.sentence);

  /// What the server says the edit waits for; null when it does not say.
  final String? sentence;
}

/// The server answered the edit of [collection], or of a single track when that
/// is null, with [e].
EditRefusal editRefusalOf(ApiException e, {CollectionScope? collection}) =>
    switch ((e.statusCode, e.errorCode)) {
      (_, _unknownBatch) => const EditWaits(null),
      _ when e.isGoneOnServer => EditTargetGone(
        collection == null
            ? trackGoneRejectionReason
            : collectionGoneRejectionReason(collection),
      ),
      // The same body would be refused again.
      (413, _) => const EditRejected(
        'The server did not accept this edit. It was too large.',
      ),
      (422, _) ||
      (409, 'name_in_use' || 'album_name_in_use') => EditRejected(_reasonOf(e)),
      // Made again, the edit gets an id of its own.
      (409, 'operation_conflict') => const EditRejected(
        'The server did not accept this edit. Make it again.',
      ),
      (409, 'revision_conflict') => const EditInConflict(),
      (409, 'unexpected_artist_merge') => const EditWouldMerge(),
      // The edit goes after the next sign-in, which is asked for elsewhere.
      (401, _) => const EditWaits(null),
      // A full disk may have room again without the person, but they have to
      // know meanwhile.
      (507, _) => EditWaits(e.serverSentence),
      // So may a file the server could not write. A batch with a sentence is no
      // longer sent by itself, so this one is told for a single track alone.
      (500, 'master_write_failed') when collection == null => EditWaits(
        e.serverSentence,
      ),
      _ => EditWaits(e.finalRefusalMessage),
    };

/// The sentence of [e] or, as an edit that would empty a track has, its text;
/// one of our own when it has neither, as for a value of the wrong type.
String _reasonOf(ApiException e) {
  if (e.serverSentence case final sentence?) return sentence;
  if (e.errorCode == 'name_in_use') {
    return 'Another track in your library already has this file name.';
  }
  final detail = e.hasStringDetail ? e.detailMessage : null;
  return detail ??
      'The server did not accept this edit. One of its values is not valid.';
}
