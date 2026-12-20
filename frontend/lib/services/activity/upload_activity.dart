import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';

/// One item per upload run that offers Cancel
/// (`UploadRunSummary.offersCancel`), read from `uploadsOverviewProvider`;
/// none while that is null.
///
/// - id `upload:<runId>`, destination `OpenUploads`.
/// - A run waiting for its folder: warning,
///   "Choose the folder again for <label>".
/// - Otherwise info: "Uploading <label>", or "Upload paused: <label>" while
///   the overview is not `available` or its transfers are paused.
/// - Progress: (filesFound - filesLeft) / filesFound; null while either is
///   unknown or filesFound is 0.
final uploadActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);
