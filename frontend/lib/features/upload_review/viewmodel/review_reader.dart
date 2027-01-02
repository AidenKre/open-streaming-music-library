import 'dart:async';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/features/upload_review/viewmodel/review_edits.dart';
import 'package:frontend/features/upload_review/viewmodel/review_files.dart';
import 'package:frontend/features/upload_review/viewmodel/review_load_failure.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:riverpod/riverpod.dart';

/// Reads the files of a review for its view model, and hears of what becomes
/// of them.
class ReviewReader {
  ReviewReader(
    this._ref,
    this.files,
    this.edits, {
    required void Function({required bool isFirst}) onOtherFile,
    required void Function(FileChange change) onChange,
    required void Function() onRead,
  }) : _onOtherFile = onOtherFile,
       _onChange = onChange,
       _onRead = onRead {
    _ref.onDispose(() => unawaited(_changes?.cancel()));
  }

  final Ref _ref;
  final ReviewFiles files;
  final ReviewEdits edits;

  /// Another file is on screen after a read; [_onRead] follows.
  final void Function({required bool isFirst}) _onOtherFile;
  final void Function(FileChange change) _onChange;

  /// Something that was read differs, or can.
  final void Function() _onRead;

  StreamSubscription<List<UploadIntentRecord>>? _changes;

  /// Why the files could not be read; null while they are read for the first
  /// time, and once they were.
  ReviewLoadFailure? failure;

  /// The number of the last read of all files that began.
  int _lastReadAll = 0;

  /// The library's tracks that are watched, by their uuids.
  final _tracks = <String, ProviderSubscription<AsyncValue<TrackUI?>>>{};

  UploadReview get _review => _ref.read(uploadReviewProvider);

  /// The library's track of the file [itemUuid], one of those of
  /// [watchTracksOf]; null until it has one.
  TrackUI? trackOf(String? itemUuid) =>
      _tracks[files[itemUuid ?? '']?.resultTrackUuid]?.read().value;

  /// The library's track [trackUuid], if it is one of those of
  /// [watchTracksOf]; null until the library has it.
  TrackUI? watchedTrack(String trackUuid) => _tracks[trackUuid]?.read().value;

  /// Watches the tracks that the files [itemUuids] became, and no others: each
  /// is read again whenever the library changes.
  void watchTracksOf(List<String?> itemUuids) {
    final wanted = {
      for (final uuid in itemUuids) ?files[uuid ?? '']?.resultTrackUuid,
    };
    _tracks.removeWhere((uuid, track) {
      final isOver = !wanted.contains(uuid);
      if (isOver) track.close();
      return isOver;
    });
    for (final uuid in wanted) {
      _tracks[uuid] ??= _ref.listen(
        libraryTrackProvider(uuid),
        (_, _) => _onRead(),
      );
    }
  }

  /// Reads all files again. Once they were read, it answers why it failed, and
  /// they stay as they were.
  Future<String?> readAll(UploadsOverview? overview) async {
    final read = _lastReadAll = files.beginRead();
    if (!files.isRead) failure = null;
    // Another review can have changed the edits since this one was shown.
    _onRead();
    final batches = files.batchesIn(overview);
    final keep = files.uuids;
    final List<UploadItem> list;
    try {
      final answers = await Future.wait([
        for (final batch in batches) _review.snapshot(batch, keep: keep),
      ]);
      if (!_ref.mounted) return null;
      list = [for (final items in answers) ...items];
    } catch (error) {
      if (files.isRead) return reviewActionFailedText(error);
      if (_ref.mounted && read == _lastReadAll) {
        failure = ReviewLoadFailure.of(error);
        _onRead();
      }
      return null;
    }
    // The user can move to another file while the edits are read.
    for (
      var shown = files.shownOf(list);
      shown != null && !edits.isLoaded(shown);
      shown = files.shownOf(list)
    ) {
      await edits.load(shown);
      if (!_ref.mounted) return null;
    }
    _takeAll(list, batches, read);
    return null;
  }

  void _takeAll(List<UploadItem> list, Set<String> batches, int read) {
    final isFirst = !files.isRead;
    final hasNewBatches = batches.length > files.batches.length;
    final before = files.current?.itemUuid;
    if (!files.takeAll(list, batches, read)) return;
    failure = null;
    if (isFirst || hasNewBatches) _listenForChanges();
    if (files.current?.itemUuid != before) _onOtherFile(isFirst: isFirst);
    _onRead();
  }

  void _listenForChanges() {
    unawaited(_changes?.cancel());
    _changes = _ref
        .read(uploadReviewIntentsProvider)([...files.batches])
        .listen(
          _hear,
          onError: (Object error, StackTrace stack) =>
              _ref.read(failureLogProvider)(
                'The states of the files could not be read',
                name: 'ReviewReader',
                error: error,
                stackTrace: stack,
              ),
        );
  }

  void _hear(List<UploadIntentRecord> records) {
    final changes = files.hear(records);
    final again = {
      ...files.unread,
      for (final change in changes) change.itemUuid,
    };
    for (final (:itemUuid, before: _, :after) in changes) {
      final isEnded =
          UploadStateGroup.reviewResolved.contains(after) ||
          after == UploadItemState.cancelled;
      if (isEnded) edits.drop(itemUuid);
    }
    _onRead();
    changes.forEach(_onChange);
    for (final uuid in again) {
      unawaited(readFile(uuid));
    }
  }

  /// Reads the file [uuid] again; until then it stays as it was read last. A
  /// read that failed is made again when the next change is heard of.
  Future<void> readFile(String uuid) async {
    final read = files.beginRead();
    files.unread.remove(uuid);
    try {
      final file = await _review.item(uuid);
      if (!_ref.mounted) return;
      files.take(file, read);
      _onRead();
    } catch (error) {
      final isFinal = error is ApiException && error.isDefinitiveRefusal;
      if (!isFinal) files.unread.add(uuid);
    }
  }
}
