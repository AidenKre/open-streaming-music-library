import 'package:drift/drift.dart' show Value;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_types.dart';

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
}
