import 'package:frontend/api/api_client.dart';

/// The reason of an edit whose body the server refused as too large (413).
const editTooLargeRejectionReason =
    'The server did not accept this edit. It was too large.';

/// The sentence the server put in the body of its answer; null when it sent
/// none. Never the error code, which a person must not read.
String? serverSentence(ApiException e) {
  for (final key in const ['message', 'msg']) {
    final value = e.details?[key];
    if (value is String && value.trim().isNotEmpty) return value;
  }
  return null;
}

/// A short human-readable reason from the server's error body (the string
/// `detail` FastAPI sends for domain rejections like an empty-track edit);
/// generic fallback for shapes we can't parse (pydantic's list detail).
String rejectionReasonFrom(ApiException e) {
  if (e.errorCode == 'name_in_use') {
    return serverSentence(e) ??
        'Another track in your library already has this file name.';
  }
  final detail = e.hasStringDetail ? e.detailMessage : null;
  if (detail != null) return detail;
  return 'Rejected by the server (invalid or locked field)';
}
