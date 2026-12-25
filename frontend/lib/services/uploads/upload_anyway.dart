// Upload anyway: a file the library already has, sent again and imported as a
// second track. Model code: nothing from ui/.
import 'package:drift/drift.dart' show Value;
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';

/// Reads the file [open] gives and describes it when its bytes are those
/// [intent] was stored with; else null and why it is not taken.
Future<(UploadSourceDescriptor?, ReselectOutcome)> describeSameFile(
  UploadIntentRecord intent,
  Future<FileUploadSource> Function() open,
) async {
  final UploadSourceDescriptor file;
  try {
    file = await UploadSourceDescriptor.of(await open());
  } on UploadSourceUnavailable {
    return (null, ReselectOutcome.unreadable);
  } on UploadSourceChanged {
    return (null, ReselectOutcome.changedWhileReading);
  }
  final same =
      file.length == intent.expectedLength &&
      file.sha256.toLowerCase() == intent.expectedSha256?.toLowerCase();
  return same
      ? (file, ReselectOutcome.accepted)
      : (null, ReselectOutcome.differentFile);
}

class UploadAnyway {
  UploadAnyway({
    required UploadIntentStore intents,
    required UploadRunStore runs,
    required DurableSubmission submissions,
    required ServerBindingRepository binding,
    required Future<FileUploadSource> Function(
      String path, {
      String? displayName,
    })
    openSource,
    required String Function() newUuid,
    required String Function() newBatchUuid,
  }) : _intents = intents,
       _runs = runs,
       _submissions = submissions,
       _binding = binding,
       _openSource = openSource,
       _newUuid = newUuid,
       _newBatchUuid = newBatchUuid;

  final UploadIntentStore _intents;
  final UploadRunStore _runs;
  final DurableSubmission _submissions;
  final ServerBindingRepository _binding;
  final Future<FileUploadSource> Function(String path, {String? displayName})
  _openSource;
  final String Function() _newUuid;
  final String Function() _newBatchUuid;

  /// Stores a new upload of the file of the row [itemUuid], in a run of its
  /// own, and dismisses that row in the same transaction. The bytes come from
  /// [picked], else from where the file was picked before; other bytes than
  /// the row's are refused. `notNeeded` when the row does not offer it
  /// ([offersUploadAnyway]) or was dismissed meanwhile. Nothing is written
  /// unless it answers `accepted`.
  Future<ReselectOutcome> store(
    String bindingToken,
    String itemUuid, {
    FileUploadSource? picked,
  }) async {
    final old = await _intents.find(bindingToken, itemUuid);
    if (old == null ||
        !offersUploadAnyway(old.state, bytesHere: old.bytesOnThisDevice)) {
      return ReselectOutcome.notNeeded;
    }
    final (file, outcome) = await describeSameFile(old, () async {
      final path = old.sourcePath;
      if (picked != null) return picked;
      if (path == null) throw const UploadSourceUnavailable();
      return _openSource(path, displayName: old.displayName);
    });
    if (file == null) return outcome;
    final stored = await _binding.runFenced(bindingToken, () async {
      if (!await _intents.dismiss(bindingToken, itemUuid)) return false;
      await _storeInPlaceOf(old, file);
      return true;
    });
    return stored ? outcome : ReselectOutcome.notNeeded;
  }

  Future<void> _storeInPlaceOf(
    UploadIntentRecord old,
    UploadSourceDescriptor file,
  ) async {
    final token = old.localBindingId;
    final run = await _runs.create(
      token,
      kind: UploadRunKind.files,
      label: selectedFilesLabel,
      autoImport: true,
      filesFound: 1,
      bytesFound: file.length,
    );
    final intent = NewUploadIntent(
      itemUuid: _newUuid(),
      batchUuid: _newBatchUuid(),
      selectionIndex: 0,
      displayName: old.displayName,
      descriptor: file,
      runId: run.runId,
      createdAtMs: old.createdAtMs,
    );
    await _intents.insertAll(token, [
      intent,
    ], state: UploadItemState.allocating);
    await freezeAllocation(
      _submissions,
      token,
      allocationRequestOf(run, [
        (await _intents.find(token, intent.itemUuid))!,
      ], importDuplicates: true),
    );
    await _runs.update(
      token,
      run.runId,
      state: UploadRunState.sending,
      filesPrepared: const Value(1),
    );
  }

  /// Writes with [writeRefused] that the server refused, for [code], a batch of
  /// [runId] with [files] to send, where that does not stop the run. For the
  /// storage limit only an upload made here is such a one: its run then counts
  /// the files as not sent, in the same transaction.
  Future<void> refuse(
    String bindingToken,
    String? runId, {
    required String code,
    required int files,
    required Future<void> Function() writeRefused,
  }) => _binding.runFenced(bindingToken, () async {
    await writeRefused();
    if (runId != null && files > 0 && code == storageLimitExceededCode) {
      await _runs.addNotSentLimit(bindingToken, runId, files);
    }
  });

  /// Whether [batchUuid] is an upload made here. Its rows do not say so: the
  /// allocation frozen in their transaction does.
  Future<bool> made(String batchUuid) async {
    final body = (await _submissions.find(batchUuid))?.frozenBodyJson;
    return body != null && AllocationRequest.frozenImportsDuplicates(body);
  }
}
