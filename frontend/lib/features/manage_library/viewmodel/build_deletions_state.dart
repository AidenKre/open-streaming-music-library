import 'package:collection/collection.dart';
import 'package:frontend/api/gated_send.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_reading.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_state.dart';
import 'package:frontend/features/manage_library/viewmodel/receipt_pages.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/deletion_history_text.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/deletion_text.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:riverpod/riverpod.dart';

/// A track of a deletion with its names, null where not known, and with what
/// the server says of it, null until it has answered.
typedef _NamedTrack = ({
  String uuid,
  DeleteJobItem? item,
  String? title,
  String? artist,
});

/// All that the state of the Deletions page is made of. [opened] are the ids of
/// the open rows, and [readings] has what the server answered, or not, for the
/// opened receipts among them.
final class DeletionsParts {
  const DeletionsParts({
    required this.reading,
    required this.notInReceipts,
    required this.pages,
    required this.tracks,
    required this.opened,
    required this.readings,
  });

  final DeletionsReading reading;

  /// The deletions that are not among the receipts yet, in no order.
  final List<DeleteJob> notInReceipts;
  final ReceiptPages pages;
  final DeletedTracks tracks;
  final Set<String> opened;
  final Map<String, AsyncValue<DeleteJob>> readings;

  bool get _retryHelps => libraryToolsRetryHelps(reading.blocked);

  DeletionsState build() {
    final rows = [
      for (final job in _ordered(notInReceipts)) _notInReceiptsRow(job),
    ];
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
      notInReceipts: rows,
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
    final ordered = jobs.reversed.toList();
    mergeSort(
      ordered,
      compare: (a, b) {
        if (a.phase.awaitsAnswer != b.phase.awaitsAnswer) {
          return a.phase.awaitsAnswer ? -1 : 1;
        }
        return (_timeMs(b) ?? 0).compareTo(_timeMs(a) ?? 0);
      },
    );
    return ordered;
  }

  static int? _timeMs(DeleteJob job) => switch (job.createdAt) {
    null => job.submittedAtMs,
    final seconds => seconds * 1000,
  };

  DeletionRow _notInReceiptsRow(DeleteJob job) {
    final named = _namedTracksOf(job);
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
        DeleteJobPhase.submitting ||
        DeleteJobPhase.unconfirmed ||
        DeleteJobPhase.accepted ||
        DeleteJobPhase.running ||
        DeleteJobPhase.completed ||
        DeleteJobPhase.partial ||
        DeleteJobPhase.failed => null,
      },
      dateText: timeMs == null ? null : reading.times.dateTime(timeMs),
      countText: named.isEmpty
          ? null
          : MediaKind.tracks.countLine(named.length),
      namesText: trackNamesText(named.map((track) => track.title)),
      needsAttention: job.phase.wentWrong,
      offersDismiss: _offersDismiss(job),
      details: opened.contains(job.operationUuid) ? _detailsOf(named) : null,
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
          : switch (readings[id]?.value ?? job) {
              final job? => _detailsOf(_namedTracksOf(job)),
              null => DeletionDetails(status: _unreadStatusOf(id)),
            },
    );
  }

  bool _offersDismiss(DeleteJob job) =>
      job.phase.wentWrong && !reading.acknowledged.contains(job.operationUuid);

  DeletionDetails _detailsOf(List<_NamedTrack> tracks) => DeletionDetails(
    status: tracks.isEmpty
        ? const ErrorStatus(message: deletionTracksFailedText, canRetry: false)
        : const ReadyStatus(),
    tracks: [for (final track in tracks) _trackOf(track)],
  );

  /// What stands in place of the tracks of the open receipt [id], which are not
  /// there.
  LoadStatus _unreadStatusOf(String id) {
    // Nothing is asked of the server meanwhile.
    final cannotAsk = reading.isOffline || !_retryHelps;
    final asked = readings[id];
    final error = asked == null || asked.isLoading ? null : asked.error;
    if (!cannotAsk && error == null) return const LoadingStatus();
    return ErrorStatus(
      message: cannotAsk || isForWantOfConnection(error!)
          ? deletionHistoryUnreachableText(
              libraryToolsUnreachable(
                blocked: reading.blocked,
                refusal: error is BindingNotVerified ? error.reason : null,
              ),
            )
          : deletionTracksFailedText,
      canRetry: _retryHelps,
    );
  }

  /// The tracks of [job]; until the server has answered, those that were sent.
  List<_NamedTrack> _namedTracksOf(DeleteJob job) => job.items.isEmpty
      ? [for (final target in job.targets) _named(target.uuidId, null)]
      : [for (final item in job.items) _named(item.uuid, item)];

  _NamedTrack _named(String uuid, DeleteJobItem? item) {
    final local = tracks[uuid];
    final names = deletedTrackNames(
      localTitle: local?.title,
      localArtist: local?.artist,
      serverTitle: item?.serverTitle,
      serverArtist: item?.serverArtist,
    );
    return (uuid: uuid, item: item, title: names.title, artist: names.artist);
  }

  DeletionTrack _trackOf(_NamedTrack track) {
    final item = track.item;
    return DeletionTrack(
      id: track.uuid,
      title: track.title == null && !tracks.isLookedUp(track.uuid)
          ? null
          : trackTitleOrUnknown(track.title),
      artist: track.artist,
      outcomeText: item == null ? null : deleteItemOutcomeText(item),
      wasNotDeleted: item != null && item.status.isTerminal && !item.isGone,
    );
  }
}
