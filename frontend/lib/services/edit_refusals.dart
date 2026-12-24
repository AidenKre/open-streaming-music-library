import 'package:frontend/api/api_client.dart';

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
