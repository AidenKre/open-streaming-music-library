import 'package:collection/collection.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_reading.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_state.dart';
import 'package:frontend/features/manage_library/viewmodel/receipt_pages.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/deletion_history_text.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/deletion_text.dart';
import 'package:frontend/services/library_tools_pages.dart';

/// All that the state of the Deletions page is made of. [opened] are the ids of
/// the open rows, and [failures] says why the tracks of a receipt could not be
/// read.
final class DeletionsParts {
  const DeletionsParts({
    required this.reading,
    required this.unfinished,
    required this.pages,
    required this.tracks,
    required this.opened,
    required this.failures,
  });

  final DeletionsReading reading;

  /// The deletions of the first part, in no order.
  final List<DeleteJob> unfinished;
  final ReceiptPages pages;
  final DeletedTracks tracks;
  final Set<String> opened;
  final Map<String, FollowFailure> failures;

  bool get _retryHelps => libraryToolsRetryHelps(reading.blocked);

  DeletionsState build() {
    final rows = [for (final job in _ordered(unfinished)) _unfinishedRow(job)];
    final receipts = [for (final job in pages.receipts) _receiptRow(job)];
    final listStatus = _listStatus;
    final hasRows = rows.isNotEmpty || receipts.isNotEmpty;
    return DeletionsState(
      status: hasRows
          ? const ReadyStatus()
          : listStatus != const ReadyStatus()
          ? listStatus
          : pages.isLoadingUnfinished
          ? const LoadingStatus()
          : const EmptyStatus(message: noDeletionsText),
      unfinished: rows,
      receipts: receipts,
      moreStatus: hasRows ? listStatus : const ReadyStatus(),
      hasMore: pages.hasMore,
    );
  }

  /// Whether the server's list is being read or could not be.
  LoadStatus get _listStatus {
    if (pages.isReading) return const LoadingStatus();
    if (pages.failure case final failure?) {
      return ErrorStatus(
        message: failure.needsConnection
            ? deletionHistoryUnreachableText(
                libraryToolsUnreachable(
                  blocked: reading.blocked,
                  refusal: failure.refusal,
                ),
              )
            : failure.after == null
            ? deletionHistoryFailedText
            : moreDeletionHistoryFailedText,
        canRetry: _retryHelps,
      );
    }
    if (pages.lacksUnfinished) {
      return pages.isLoadingUnfinished
          ? const LoadingStatus()
          : ErrorStatus(
              message: deletionHistoryFailedText,
              canRetry: _retryHelps,
            );
    }
    return const ReadyStatus();
  }

  /// Those the server has not answered first, then the newest first, by the
  /// server's time or else this device's. Of two of one time, the one that
  /// became known later is first.
  static List<DeleteJob> _ordered(List<DeleteJob> jobs) {
    bool isUnanswered(DeleteJob job) =>
        job.phase == DeleteJobPhase.submitting ||
        job.phase == DeleteJobPhase.unconfirmed;
    final ordered = jobs.reversed.toList();
    mergeSort(
      ordered,
      compare: (a, b) {
        if (isUnanswered(a) != isUnanswered(b)) return isUnanswered(a) ? -1 : 1;
        return (_timeMs(b) ?? 0).compareTo(_timeMs(a) ?? 0);
      },
    );
    return ordered;
  }

  static int? _timeMs(DeleteJob job) => switch (job.createdAt) {
    null => job.submittedAtMs,
    final seconds => seconds * 1000,
  };

  DeletionRow _unfinishedRow(DeleteJob job) {
    final tracks = _tracksOf(job);
    final timeMs = _timeMs(job);
    return DeletionRow(
      id: job.operationUuid,
      statusText: jobPhaseText(job.phase),
      reason: switch (job.phase) {
        DeleteJobPhase.rejected => deletionErrorText(
          job.rejectionCode,
          sentence: job.rejectionMessage,
        ),
        DeleteJobPhase.unknown => deletionResultUnknownText,
        _ => null,
      },
      dateText: timeMs == null ? null : reading.times.dateTime(timeMs),
      countText: tracks.isEmpty
          ? null
          : MediaKind.tracks.countLine(tracks.length),
      namesText: trackNamesText([
        for (final track in tracks)
          if (track.title != unknownTrackName) track.title,
      ]),
      needsAttention: job.phase.wentWrong,
      offersDismiss: _offersDismiss(job),
      details: opened.contains(job.operationUuid) ? _detailsOf(tracks) : null,
    );
  }

  DeletionRow _receiptRow(DeletionJobSummaryDto receipt) {
    final id = receipt.operationUuid;
    final phase = DeleteJobPhase.fromStatus(receipt.status);
    final job = reading.jobs[id];
    return DeletionRow(
      id: id,
      statusText: jobPhaseText(phase),
      reason: null,
      dateText: reading.times.dateTime(receipt.createdAt * 1000),
      countText: MediaKind.tracks.countLine(receipt.itemCount),
      namesText: null,
      needsAttention: phase.wentWrong,
      offersDismiss: job != null && _offersDismiss(job),
      details: !opened.contains(id)
          ? null
          : job != null
          ? _detailsOf(_tracksOf(job))
          : DeletionDetails(status: _unreadStatusOf(id)),
    );
  }

  bool _offersDismiss(DeleteJob job) =>
      job.phase.wentWrong && !reading.acknowledged.contains(job.operationUuid);

  static DeletionDetails _detailsOf(List<DeletionTrack> tracks) =>
      DeletionDetails(
        status: tracks.isEmpty
            ? const ErrorStatus(
                message: deletionTracksFailedText,
                canRetry: false,
              )
            : const ReadyStatus(),
        tracks: tracks,
      );

  /// What stands in place of the tracks of the open receipt [id], which are not
  /// there.
  LoadStatus _unreadStatusOf(String id) {
    // The job manager asks nothing meanwhile and may not say so.
    final cannotAsk = reading.isOffline || !_retryHelps;
    final failure = cannotAsk ? FollowFailure.needsConnection : failures[id];
    return switch (failure) {
      null => const LoadingStatus(),
      FollowFailure.needsConnection => ErrorStatus(
        message: deletionHistoryUnreachableText(
          libraryToolsUnreachable(blocked: reading.blocked),
        ),
        canRetry: _retryHelps,
      ),
      FollowFailure.unreadable => ErrorStatus(
        message: deletionTracksFailedText,
        canRetry: _retryHelps,
      ),
    };
  }

  /// The tracks of [job]; until the server has answered, those that were sent.
  List<DeletionTrack> _tracksOf(DeleteJob job) => job.items.isEmpty
      ? [for (final target in job.targets) _trackOf(target.uuidId)]
      : [for (final item in job.items) _trackOf(item.uuid, item)];

  DeletionTrack _trackOf(String uuid, [DeleteJobItem? item]) {
    final local = tracks[uuid];
    final names = deletedTrackNames(
      localTitle: local?.title,
      localArtist: local?.artist,
      serverTitle: item?.serverTitle,
      serverArtist: item?.serverArtist,
    );
    final isKnown = names.title != unknownTrackName || tracks.isLookedUp(uuid);
    return DeletionTrack(
      id: uuid,
      title: isKnown ? names.title : null,
      artist: names.artist,
      outcomeText: item == null ? null : deleteItemOutcomeText(item),
      wasNotDeleted: item != null && item.status.isTerminal && !item.isGone,
    );
  }
}
