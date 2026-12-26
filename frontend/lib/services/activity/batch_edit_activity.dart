import 'package:frontend/database/database.dart' show PendingEdit;
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/services/batch_edit_follower.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:riverpod/riverpod.dart';

/// Each edit of a whole album or artist that the server saves in the
/// background, and each saved one whose files it has still to write.
final batchEditActivityProvider = Provider<List<ActivityItem>>((ref) {
  final sent = ref.watch(sentBatchEditsProvider).value ?? const [];
  final told = ref.watch(followedBatchEditsProvider);
  return [
    for (final batch in sent) _editItem(batch, told.progress[batch.batchId]),
    for (final MapEntry(key: batchId, value: left) in told.filesLeft.entries)
      _filesItem(batchId, left),
  ];
});

ActivityItem _editItem(PendingEdit batch, double? progress) {
  final name = editCollectionName(
    isAlbum: batch.albumId != null,
    originalValuesJson: batch.originalValuesJson,
  );
  return ActivityItem(
    id: 'batch-edit:${batch.batchId}',
    kind: ActivityKind.batchEdit,
    severity: ActivitySeverity.info,
    title: 'Editing $name',
    endedTitle: 'Edit of $name ended',
    isWork: true,
    progress: progress,
  );
}

/// [left] is null while the number of files is not known.
ActivityItem _filesItem(String batchId, int? left) {
  final files = left == null ? 'Files' : countText(left, '1 file', 'files');
  return ActivityItem(
    id: 'batch-edit-files:$batchId',
    kind: ActivityKind.batchEdit,
    severity: ActivitySeverity.info,
    title: '$files still updating',
    endedTitle: 'Files updated',
    isWork: true,
  );
}
