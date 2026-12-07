// The seam for review actions (commit, resolve-duplicate). The manager sends
// through this interface; the default is the HTTP transport over
// [UploadsApi].
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/api/uploads_api.dart';

/// Which review action a request is, with the submission kind its request
/// record is stored under (and the record pruner reaches).
enum ReviewActionKind {
  commit('upload_commit'),
  resolveDuplicate('upload_resolve_duplicate');

  const ReviewActionKind(this.submissionKind);

  final String submissionKind;
}

/// Sends one frozen review request and returns the receipt it is stored
/// under: at least the item's `state`.
abstract interface class UploadReviewTransport {
  Future<Map<String, dynamic>> send(
    ReviewActionKind kind,
    String itemUuid,
    String frozenBodyJson, {
    Future<void>? abortTrigger,
  });
}

/// Sends review requests through [UploadsApi] and returns the item's
/// receipt (`UploadItem.toReceipt`).
class HttpUploadReviewTransport implements UploadReviewTransport {
  HttpUploadReviewTransport(this._api);
  final UploadsApi _api;

  @override
  Future<Map<String, dynamic>> send(
    ReviewActionKind kind,
    String itemUuid,
    String frozenBodyJson, {
    Future<void>? abortTrigger,
  }) async {
    final item = switch (kind) {
      ReviewActionKind.commit => await _api.commit(
        itemUuid,
        frozenBodyJson,
        abortTrigger: abortTrigger,
      ),
      ReviewActionKind.resolveDuplicate => await _api.resolveDuplicate(
        itemUuid,
        frozenBodyJson,
        abortTrigger: abortTrigger,
      ),
    };
    return item.toReceipt();
  }
}

final uploadReviewTransportProvider = Provider<UploadReviewTransport>(
  (ref) => HttpUploadReviewTransport(ref.read(uploadsApiProvider)),
);
