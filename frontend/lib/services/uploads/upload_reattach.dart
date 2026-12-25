import 'dart:developer' as developer;

import 'package:drift/drift.dart' show Value;
import 'package:frontend/api/gated_send.dart' show BindingWait;
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_types.dart';

/// The waiting intents of [_waiting] that the server still waits for as well.
/// Before the first intent of a batch is given out, the server is asked for
/// that batch once; the intents whose items ended there are written so, and a
/// file of theirs is a new one. When the server cannot be asked, the batch's
/// intents are given out as they are. Made for one preparation.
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

  static const _pageSize = 100;

  final ReattachLookup _waiting;
  final UploadsApi _api;
  final UploadIntentStore _intents;
  final String _token;

  /// Completes when the preparation is stopped, which ends a call.
  final Future<void> Function() _stopped;

  final _askedBatches = <String>{};

  @override
  Future<String?> waitingIntentFor(String sha256, int length) async {
    while (true) {
      final itemUuid = await _waiting.waitingIntentFor(sha256, length);
      if (itemUuid == null) return null;
      final batch = (await _intents.find(_token, itemUuid))?.batchUuid;
      if (batch == null || !_askedBatches.add(batch)) return itemUuid;
      await _writeEnded(batch);
    }
  }

  Future<void> _writeEnded(String batch) async {
    final List<UploadItem> ended;
    try {
      ended = await _endedItems(batch);
    } catch (e) {
      if (isBatchForgotten(e)) return _writeForgotten(batch);
      developer.log('${e.runtimeType}', name: 'ServerCheckedReattach');
      return;
    }
    for (final item in ended) {
      await _write([item.itemUuid], item.state, item.error?.code);
    }
  }

  Future<List<UploadItem>> _endedItems(String batch) async {
    final ended = <UploadItem>[];
    final cursors = <String>{};
    String? after;
    do {
      final page = await _api.listItems(
        batch,
        after: after,
        limit: _pageSize,
        wait: BindingWait.failFast,
        abortTrigger: _stopped(),
      );
      ended.addAll(
        page.items.where((i) => UploadStateGroup.ended.contains(i.state)),
      );
      after = page.nextAfter;
    } while (after != null && cursors.add(after));
    return ended;
  }

  Future<void> _writeForgotten(String batch) async {
    final rows = await _intents.forBatches(_token, {
      batch,
    }, UploadStateGroup.waitingForBytes.states);
    await _write(
      [for (final row in rows) row.itemUuid],
      UploadItemState.expired,
      batchForgottenCode,
    );
  }

  Future<void> _write(
    List<String> itemUuids,
    UploadItemState state,
    String? code,
  ) => _intents.update(
    _token,
    itemUuids,
    lastState: Value(state.wireName),
    lastErrorCode: Value(code),
    onlyIfStateIn: UploadStateGroup.waitingForBytes.states,
  );
}
