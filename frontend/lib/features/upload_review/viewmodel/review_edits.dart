import 'dart:async';

import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:riverpod/riverpod.dart';

/// The edits of the files under review, one for all open reviews: an upload can
/// be open in several. They are kept on this device too, so that they are there
/// when a page is opened again.
class ReviewEdits {
  ReviewEdits(this._ref);

  final Ref _ref;

  /// Of every file that was shown, also when it has none.
  final _edits = <String, MetadataEdit>{};

  final _unread = <String>{};

  /// Whether the edits of [uuid] were asked for, also when that failed.
  bool isLoaded(String uuid) => _edits.containsKey(uuid) || isUnread(uuid);

  /// Whether the edits of [uuid] could not be read, so that it can have some.
  bool isUnread(String? uuid) => _unread.contains(uuid);

  MetadataEdit of(String? uuid) => _edits[uuid] ?? const MetadataEdit.empty();

  /// Reads the edits of [uuid] unless that was done; after a failure it tries
  /// again.
  Future<void> load(String uuid) async {
    if (_edits.containsKey(uuid)) return;
    try {
      final edit = await _ref.read(uploadReviewProvider).draftOf(uuid);
      _edits.putIfAbsent(uuid, () => edit);
      _unread.remove(uuid);
    } catch (error, stack) {
      if (!_edits.containsKey(uuid)) _unread.add(uuid);
      _log('The edits of a file could not be read', error, stack);
    }
  }

  void set(String uuid, MetadataEdit edit) {
    _edits[uuid] = edit;
    _unread.remove(uuid);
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

/// Its edits leave the memory with the last open review.
final reviewEditsProvider = Provider.autoDispose<ReviewEdits>(ReviewEdits.new);
