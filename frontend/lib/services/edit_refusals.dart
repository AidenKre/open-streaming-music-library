import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/library_scope.dart';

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

/// The answer settles nothing, and the same edit may be accepted later.
final class EditWaits extends EditRefusal {
  const EditWaits(this.sentence);

  /// What the server says the edit waits for; null when it does not say.
  final String? sentence;
}

/// The server answered the edit of [collection], or of a single track when that
/// is null, with [e].
EditRefusal editRefusalOf(ApiException e, {CollectionScope? collection}) =>
    throw UnimplementedError();

/// The reason of an edit whose body the server refused as too large (413).
const editTooLargeRejectionReason =
    'The server did not accept this edit. It was too large.';

/// A short human-readable reason from the server's error body: its sentence, or
/// the string `detail` FastAPI sends for domain rejections like an empty-track
/// edit; generic fallback for shapes we can't parse (pydantic's list detail).
String rejectionReasonFrom(ApiException e) {
  if (e.serverSentence case final sentence?) return sentence;
  if (e.errorCode == 'name_in_use') {
    return 'Another track in your library already has this file name.';
  }
  final detail = e.hasStringDetail ? e.detailMessage : null;
  if (detail != null) return detail;
  return 'Rejected by the server (invalid or locked field)';
}
