part of 'upload_intent_store.dart';

/// The most batches one look for forgotten uploads reads.
const _standingPage = 100;

extension ForgottenUploads on UploadIntentStore {
  /// The files [itemUuids], of an upload the server no longer knows, end as
  /// expired; one whose state is not in [onlyIfStateIn] is left alone.
  Future<void> expireForgotten(
    String bindingToken,
    List<String> itemUuids, {
    required Set<UploadItemState> onlyIfStateIn,
  }) => update(
    bindingToken,
    itemUuids,
    lastState: Value(UploadItemState.expired.wireName),
    lastErrorCode: const Value(batchForgottenCode),
    onlyIfStateIn: onlyIfStateIn,
  );

  /// A page of the batches with a row in one of [states], in id order from
  /// [after]; `next` is where the following page starts, `''` after the last.
  Future<({List<String> batches, String next})> standingBatches(
    String bindingToken,
    Set<UploadItemState> states, {
    required String after,
  }) async {
    final rows = await _db
        .customSelect(
          // By state: by batch, SQLite would walk every row of the sign-in.
          'SELECT DISTINCT batch_uuid FROM upload_intents '
          'INDEXED BY idx_upload_intents_state '
          'WHERE local_binding_id = ? AND batch_uuid > ? AND last_state IN '
          '(${List.filled(states.length, '?').join(', ')}) '
          'ORDER BY batch_uuid LIMIT $_standingPage',
          variables: [
            for (final value in [bindingToken, after, ...states.wireNames])
              Variable<String>(value),
          ],
        )
        .get();
    final batches = [for (final r in rows) r.read<String>('batch_uuid')];
    return (
      batches: batches,
      next: batches.length < _standingPage ? '' : batches.last,
    );
  }

  /// [expireForgotten] for every file of [batchUuid], none of them read.
  Future<void> expireForgottenBatch(
    String bindingToken,
    String batchUuid, {
    required Set<UploadItemState> onlyIfStateIn,
  }) => _binding.runFenced(bindingToken, () async {
    await (_db.update(_db.uploadIntents)..where(
          (t) =>
              t.localBindingId.equals(bindingToken) &
              t.batchUuid.equals(batchUuid) &
              t.lastState.isIn(onlyIfStateIn.wireNames),
        ))
        .write(
          UploadIntentsCompanion(
            lastState: Value(UploadItemState.expired.wireName),
            lastErrorCode: const Value(batchForgottenCode),
            updatedAt: Value(_clock.nowUtcMs()),
          ),
        );
  });
}
