// One builder for a local upload intent row in tests, so a new field of
// UploadIntentRecord is added here once instead of in every test file. Every
// default is a hand-written fixture value (nothing computed by production
// code); a test passes whatever it asserts on.
import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';

UploadIntentRecord intentRecord(
  String itemUuid, {
  String batchUuid = 'b-1',
  String? parentItemUuid,
  int selectionIndex = 0,
  String displayName = 'song.flac',
  String state = 'review_ready',
  String? lastErrorCode,
  String? operationUuid,
  String? transferOperationUuid,
  int? reviewGeneration,
  String? draftJson,
  String localBindingId = 'bind',
  int createdAtMs = 0,
  int updatedAtMs = 0,
  int? expectedLength,
  String? expectedSha256,
  UploadSourceDescriptor? descriptor,
  String? runId,
  String? sourcePath,
  bool? lastErrorRetryable,
}) => UploadIntentRecord(
  itemUuid: itemUuid,
  batchUuid: batchUuid,
  parentItemUuid: parentItemUuid,
  selectionIndex: selectionIndex,
  displayName: displayName,
  lastState: state,
  lastErrorCode: lastErrorCode,
  operationUuid: operationUuid,
  transferOperationUuid: transferOperationUuid,
  reviewGeneration: reviewGeneration,
  draftJson: draftJson,
  localBindingId: localBindingId,
  createdAtMs: createdAtMs,
  updatedAtMs: updatedAtMs,
  expectedLength: expectedLength,
  expectedSha256: expectedSha256,
  descriptor: descriptor,
  runId: runId,
  sourcePath: sourcePath,
  lastErrorRetryable: lastErrorRetryable,
);

/// A new intent for `UploadIntentStore.insertAll`: [descriptor] when given,
/// else a source `/music/<item>.flac` of `100 + index` bytes.
NewUploadIntent newIntent(
  String itemUuid, {
  int index = 0,
  String batch = 'b-1',
  String? runId,
  UploadSourceDescriptor? descriptor,
}) => NewUploadIntent(
  itemUuid: itemUuid,
  batchUuid: batch,
  selectionIndex: index,
  displayName: '$itemUuid.flac',
  runId: runId,
  descriptor:
      descriptor ??
      UploadSourceDescriptor(
        path: '/music/$itemUuid.flac',
        length: 100 + index,
        sha256: 'ab' * 32,
        mtimeMs: null,
      ),
);

extension ListedNow on UploadIntentStore {
  /// Takes [listed] as the answer to a read that began just now.
  Future<void> takeListedNow(String token, List<UploadItem> listed) async {
    final before = {
      for (final item in listed)
        if (await find(token, item.itemUuid) case final row?)
          row.itemUuid: row.state,
    };
    await takeListed(token, listed, before: before);
  }
}

/// Inserts one upload run row for [bindingToken]. A count left out stays
/// NULL (unknown); a count passed, even 0, is written as given.
Future<void> seedUploadRun(
  AppDatabase db, {
  required String runId,
  required String bindingToken,
  required String state,
  String kind = 'files',
  String label = 'Selected files',
  bool autoImport = false,
  int createdAt = 1,
  int updatedAt = 1,
  int? filesFound,
  int? bytesFound,
  int? filesPrepared,
  int? alreadyOnServer,
  int? leftOut,
  int? notSentLimit,
}) => db
    .into(db.uploadRuns)
    .insert(
      UploadRunsCompanion.insert(
        runId: runId,
        localBindingId: bindingToken,
        kind: kind,
        label: label,
        autoImport: autoImport,
        state: state,
        createdAt: createdAt,
        updatedAt: updatedAt,
        filesFound: Value.absentIfNull(filesFound),
        bytesFound: Value.absentIfNull(bytesFound),
        filesPrepared: Value.absentIfNull(filesPrepared),
        alreadyOnServer: Value.absentIfNull(alreadyOnServer),
        leftOut: Value.absentIfNull(leftOut),
        notSentLimit: Value.absentIfNull(notSentLimit),
      ),
    );

/// One file row of an unpacked ZIP's file list.
UploadChildRow uploadChildRow(
  String uuid, {
  String? displayName,
  UploadItemState state = UploadItemState.validating,
  String statusText = 'Checking',
  String? detailText,
  bool needsAttention = false,
  bool offersReviewTags = false,
}) => UploadChildRow(
  itemUuid: uuid,
  displayName: displayName ?? '$uuid.flac',
  state: state,
  statusText: statusText,
  detailText: detailText,
  needsAttention: needsAttention,
  offersReviewTags: offersReviewTags,
);
