// An upload that ended over the storage limit and whose ZIP was unpacked: the
// files of the ZIP are in no run's counts, so only the server's tally of the
// run's batches knows whether some still wait for review.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/dismissed_uploads.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_uploads_api.dart' show batchJson;

const _run = UploadRun(
  runId: 'r',
  localBindingId: 'bind',
  kind: 'files',
  label: 'Selected files',
  rootPath: null,
  autoImport: false,
  state: 'stopped_at_limit',
  filesFound: 31,
  bytesFound: null,
  filesPrepared: 31,
  alreadyOnServer: null,
  leftOut: null,
  notSentLimit: 30,
  createdAt: 1,
  updatedAt: 1,
);

const _counts = {
  'r': {UploadItemState.expanded: 1},
};

/// The batch of the ZIP, its twelve files all in [group] of the server's
/// tally; without a [group] the server sends no tally.
UploadBatch _batch(String? group) => UploadBatch.fromJson({
  ...batchJson('b', itemCount: 13),
  if (group != null)
    'tally': {
      for (final key in [
        'imported',
        'skipped',
        'need_review',
        'failed',
        'waiting_to_check',
        'queued',
        'uploading',
        'importing',
        'cancelled',
        'expired',
      ])
        key: key == group ? 12 : 0,
    },
});

/// Whether the run can be dismissed; [batch] null: it is not read yet.
/// [unlisted]: a batch of the run with files waiting here that is not listed.
bool _offersDismiss(UploadBatch? batch, {String? unlisted}) => offersDismissRun(
  UploadsOverview.of(
    availability: UploadsAvailability.available,
    runs: [_run],
    runCounts: _counts,
    batches: {if (batch != null) 'b': batch},
    tallyReads: UploadTallyReads(
      batchRuns: {if (batch != null) 'b': 'r'},
      selfCancelled: const {},
      batchesRead: {if (batch != null) 'b'},
      unsentBatchRuns: {if (unlisted != null) unlisted: 'r'},
    ),
  ).runs.single,
);

void main() {
  _zipDismissTests();
}

void _zipDismissTests() {
  test(
    'no Dismiss while files of the ZIP wait for review or for their check, '
    'or while the server has not told; a dismissed upload stays away',
    () async {
      expect(_offersDismiss(_batch('need_review')), isFalse);
      expect(_offersDismiss(_batch('waiting_to_check')), isFalse);
      expect(_offersDismiss(null), isFalse);
      expect(_offersDismiss(_batch(null)), isFalse);
      expect(_offersDismiss(_batch('imported')), isTrue);
      expect(
        _offersDismiss(_batch('imported'), unlisted: 'other'),
        isFalse,
        reason: 'the tally of the unlisted batch is not known',
      );

      // The list of runs is filtered without any tally.
      SharedPreferences.setMockInitialValues({
        'dismissedUploads': ['r'],
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(dismissedUploadsProvider.future);
      final listed = Provider((ref) => watchNotDismissed(ref, [_run], _counts));
      expect(container.read(listed), isEmpty);
    },
  );
}
