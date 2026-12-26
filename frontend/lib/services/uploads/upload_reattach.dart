import 'dart:developer' as developer;

import 'package:drift/drift.dart' show Value;
import 'package:frontend/api/gated_send.dart' show BindingWait;
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/forgotten_uploads.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_pages.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_types.dart';

/// The waiting intents of [_waiting], without those that ended on the server.
/// Before the first intent of a batch is given out, the server is asked for
/// that batch once; the intents whose items ended there are written so, and a
/// file of theirs is a new one. When the server cannot be asked, the batch's
/// intents are given out as they are. An intent the server was not told of yet
/// is given out unasked. Made for one preparation.
class ServerCheckedReattach implements ReattachLookup {
  ServerCheckedReattach({
    required ReattachLookup waiting,
    required UploadsApi api,
    required UploadIntentStore intents,
    required String bindingToken,
    required Future<void> Function() stopped,
  }) : _waiting = waiting,
       _api = api,
       _intents = intents,
       _token = bindingToken,
       _stopped = stopped;

  final ReattachLookup _waiting;
  final UploadsApi _api;
  final UploadIntentStore _intents;
  final String _token;

  /// Completes when the preparation is stopped, which ends a call.
  final Future<void> Function() _stopped;

  final _askedBatches = <String>{};

  /// Asks once for each batch, and not for one the server was not told of.
  @override
  Future<void> writeEnded(UploadIntentRecord intent) async {
    if (intent.state == UploadItemState.allocating ||
        !_askedBatches.add(intent.batchUuid)) {
      return;
    }
    await _askBatch(intent.batchUuid);
  }

  @override
  Future<String?> waitingIntentFor(String sha256, int length) async {
    while (true) {
      final itemUuid = await _waiting.waitingIntentFor(sha256, length);
      if (itemUuid == null) return null;
      final intent = await _intents.find(_token, itemUuid);
      if (intent == null ||
          intent.state == UploadItemState.allocating ||
          _askedBatches.contains(intent.batchUuid)) {
        return itemUuid;
      }
      await writeEnded(intent);
    }
  }

  Future<void> _askBatch(String batch) async {
    final List<UploadItem> ended;
    try {
      ended = await _endedItems(batch);
    } catch (e) {
      if (isBatchForgotten(e)) return _writeForgotten(batch);
      developer.log('${e.runtimeType}', name: 'ServerCheckedReattach');
      return;
    }
    for (final item in ended) {
      await _intents.update(
        _token,
        [item.itemUuid],
        lastState: Value(item.state.wireName),
        lastErrorCode: Value(item.error?.code),
        onlyIfStateIn: UploadStateGroup.waitingForBytes.states,
      );
    }
  }

  Future<List<UploadItem>> _endedItems(String batch) async => [
    await for (final items in uploadItemPages(
      _api,
      batch,
      wait: BindingWait.failFast,
      abortTrigger: _stopped(),
    ))
      ...items.where((i) => UploadStateGroup.ended.contains(i.state)),
  ];

  Future<void> _writeForgotten(String batch) async {
    final rows = await _intents.forBatches(_token, {
      batch,
    }, UploadStateGroup.waitingForBytes.states);
    await _intents.expireForgotten(_token, [
      for (final row in rows) row.itemUuid,
    ], onlyIfStateIn: UploadStateGroup.waitingForBytes.states);
  }
}
