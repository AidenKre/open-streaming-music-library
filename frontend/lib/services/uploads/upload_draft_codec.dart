// The review page's saved edits as kept in a local intent's `draft_json`.
// Its own file so that the upload manager can read a draft without importing
// the review model, which imports the manager. Model code: nothing from ui/.
import 'dart:convert';

import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';

/// `{"v":1,"edits":{key: value}}`; a null value is an explicit clear.
String encodeDraft(MetadataEdit edit) =>
    jsonEncode({'v': 1, 'edits': edit.toPayload()});

/// The draft in [json], or no edits when it is absent, malformed or of the
/// wrong shape. Keys that are not editable fields are dropped.
MetadataEdit decodeDraft(String? json) {
  if (json == null) return const MetadataEdit.empty();
  try {
    final m = jsonDecode(json);
    if (m is! Map || m['v'] != 1 || m['edits'] is! Map) {
      return const MetadataEdit.empty();
    }
    var edit = const MetadataEdit.empty();
    for (final MapEntry(:key, :value) in (m['edits'] as Map).entries) {
      if (key is String && editableMetadataColumns.contains(key)) {
        edit = edit.set(key, value);
      }
    }
    return edit;
  } catch (_) {
    return const MetadataEdit.empty();
  }
}
