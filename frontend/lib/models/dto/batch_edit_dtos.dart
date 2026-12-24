/// Reads the server's answers about one edit of a whole album or artist. One
/// without a needed field is a [FormatException].
library;

import 'package:frontend/models/batch_edit.dart';

/// The answer to the request that sent the batch [batchId].
BatchEditAnswer batchEditAnswerFromJson(
  Map<String, dynamic> json, {
  required String batchId,
}) => throw UnimplementedError();

/// The answer to the question where a batch stands.
BatchEditAnswer batchEditStatusFromJson(Map<String, dynamic> json) =>
    throw UnimplementedError();

/// The current revision of each track the server has a newer version of, from
/// the [detail] of its `revision_conflict` error.
Map<String, int> batchEditConflictsFromJson(Map<String, dynamic> detail) =>
    throw UnimplementedError();
