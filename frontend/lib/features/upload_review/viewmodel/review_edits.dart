import 'dart:async';

import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:riverpod/riverpod.dart';

/// The edits of the files of a review. They are kept on this device too, so
/// that they are there when the page is opened again.
class ReviewEdits {
  ReviewEdits(this._ref);

  final Ref _ref;

  /// Of every file that was shown, also when it has none.
  final _edits = <String, MetadataEdit>{};

  bool isLoaded(String uuid) => _edits.containsKey(uuid);

  MetadataEdit of(String? uuid) => _edits[uuid] ?? const MetadataEdit.empty();

  Future<void> load(String uuid) async {
    if (isLoaded(uuid)) return;
    var edit = const MetadataEdit.empty();
    try {
      edit = await _ref.read(uploadReviewProvider).draftOf(uuid);
    } catch (error, stack) {
      _log('The edits of a file could not be read', error, stack);
    }
    _edits.putIfAbsent(uuid, () => edit);
  }

  void set(String uuid, MetadataEdit edit) {
    _edits[uuid] = edit;
    unawaited(_keep(uuid, edit));
  }

  void drop(String uuid) => set(uuid, const MetadataEdit.empty());

  Future<void> _keep(String uuid, MetadataEdit edit) async {
    try {
      await _ref.read(uploadReviewProvider).saveDraft(uuid, edit);
    } catch (error, stack) {
      _log('The edits of a file could not be kept', error, stack);
    }
  }

  void _log(String message, Object error, StackTrace stack) {
    if (!_ref.mounted) return;
    _ref.read(failureLogProvider)(
      message,
      name: 'ReviewEdits',
      error: error,
      stackTrace: stack,
    );
  }
}
