/// Reads the server's answers about one edit of a whole album or artist. One
/// without a needed field is a [FormatException].
library;

import 'dart:convert';

import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/json_fields.dart';

/// The answer to the request that sent the batch [batchId].
BatchEditAnswer batchEditAnswerFromJson(
  Map<String, dynamic> json, {
  required String batchId,
}) {
  final isAccepted = json['batch_id'] == batchId && !json.containsKey('tracks');
  return isAccepted ? const BatchEditRunning() : _savedFromJson(json);
}

/// The answer to the question where a batch stands. [servedBy] is the identity
/// of the server that gave it.
BatchEditStatus batchEditStatusFromJson(
  Map<String, dynamic> json, {
  String? servedBy,
}) {
  final status = jsonString(json, 'status');
  if (status == 'refused') {
    return BatchEditRefused(
      ApiException(
        jsonInt(json, 'status_code'),
        jsonEncode({'detail': json['detail']}),
        servedBy: servedBy,
      ),
    );
  }
  if (status == 'saved') {
    return _savedFromJson(
      jsonObject(json['result'], 'result'),
      filesLeft: jsonInt(json, 'files_pending'),
    );
  }
  return BatchEditRunning(
    progress: jsonInt(json, 'tracks_prepared') / jsonInt(json, 'track_count'),
  );
}

BatchEditSaved _savedFromJson(Map<String, dynamic> json, {int? filesLeft}) {
  final tracks = _objects(json, 'tracks');
  return BatchEditSaved(
    revisions: {
      for (final track in tracks)
        jsonString(track, 'uuid_id'): jsonInt(track, 'revision'),
    },
    unwritten: {
      for (final track in tracks)
        if (!jsonBool(track, 'master_written')) jsonString(track, 'uuid_id'),
    },
    filesLeft: filesLeft,
  );
}

/// The current revision of each track the server has a newer version of, from
/// the [detail] of its `revision_conflict` error.
Map<String, int> batchEditConflictsFromJson(Map<String, dynamic> detail) => {
  for (final track in _objects(detail, 'conflicts'))
    jsonString(track, 'uuid_id'): jsonInt(track, 'current_revision'),
};

/// The artist who has the new name, from the [detail] of the server's
/// `unexpected_artist_merge` error.
UnexpectedMerge unexpectedMergeFromJson(Map<String, dynamic> detail) => (
  artistId: jsonInt(detail, 'artist_id'),
  artistName: jsonString(detail, 'artist_name'),
);

List<Map<String, dynamic>> _objects(Map<String, dynamic> json, String key) => [
  for (final entry in jsonList(json, key)) jsonObject(entry, 'a $key entry'),
];
