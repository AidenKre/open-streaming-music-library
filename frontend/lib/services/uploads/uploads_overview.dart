// What the Uploads page shows, computed from the local upload intents, the
// running transfers' progress and whether network work is possible. The
// review and attention predicates and the shared state sets live in
// upload_item_rules.dart.
import 'dart:math' as math;

import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart'
    show UploadBatch, UploadTally, UploadUsage;
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart'
    show UploadRun, UploadRunStore;
import 'package:frontend/services/uploads/upload_status_text.dart';

/// The storage line: what the library and the uploads waiting on
/// the server take, against the limit. Null while a field it needs is
/// unknown, so an unknown size is never shown as zero. When the bytes queued
/// to upload are known and above 0, ", {size} queued to upload" follows;
/// an unknown or 0 figure adds nothing.
String? usageLineText(UploadUsage? usage) {
  if (usage == null) return null;
  final library = usage.libraryBytes;
  final waiting = usage.waitingBytes;
  final unknownSizes = usage.librarySizesUnknown;
  if (library == null || waiting == null || unknownSizes == null) return null;
  final used = formatBytes(library + waiting);
  final atLeast = unknownSizes > 0 ? 'At least ' : '';
  final line = switch (usage.limit) {
    SizeLimitBytes(:final bytes) =>
      '$atLeast$used of ${formatBytes(bytes)} used',
    SizeLimitNone() => '$atLeast$used used',
    SizeLimitUnknown() => null,
  };
  if (line == null) return null;
  final queued = usage.queuedBytes;
  if (queued == null || queued <= 0) return line;
  return '$line, ${formatBytes(queued)} queued to upload';
}

/// How many files wait to be checked by the server; null at 0
/// and while the count is unknown.
String? waitingToCheckText(UploadUsage? usage) {
  final n = usage?.waitingToCheck;
  if (n == null || n <= 0) return null;
  return '${formatCount(n)} ${n == 1 ? 'file' : 'files'} waiting to be checked';
}

/// Said while the server holds its background work back and files wait to be
/// checked; null otherwise and while either is unknown.
String? serverBusyText(UploadUsage? usage) {
  final waiting = usage?.waitingToCheck;
  if (usage?.backgroundPaused != true || waiting == null || waiting <= 0) {
    return null;
  }
  return 'The server is busy. Checking is slower until it is quieter.';
}

/// The line over one tally: "{n} files", then the groups that are above 0,
/// joined with " · ", and the run's files left out. A null [total] (the run
/// has not counted its files yet) leaves "{n} files" out, so the line starts
/// with its first group; null when nothing is left to show. [needAttention]
/// counts the run's files that wait on the person (see `tallyOf`).
String? tallyText({
  required int? total,
  required UploadTally tally,
  int leftOut = 0,
  int needAttention = 0,
}) {
  return joinKnownFacts([
    if (total != null) '${formatCount(total)} ${total == 1 ? 'file' : 'files'}',
    if (tally.imported > 0) '${formatCount(tally.imported)} imported',
    if (tally.skipped > 0)
      '${formatCount(tally.skipped)} skipped (already in your library)',
    if (tally.needReview > 0)
      '${formatCount(tally.needReview)} '
          '${tally.needReview == 1 ? 'needs' : 'need'} review',
    if (tally.failed > 0) '${formatCount(tally.failed)} failed',
    if (needAttention > 0)
      '${formatCount(needAttention)} '
          '${needAttention == 1 ? 'needs' : 'need'} attention',
    if (tally.waitingToCheck > 0)
      '${formatCount(tally.waitingToCheck)} waiting to be checked',
    if (tally.queued > 0) '${formatCount(tally.queued)} queued',
    if (tally.uploading > 0) '${formatCount(tally.uploading)} uploading',
    if (tally.importing > 0) '${formatCount(tally.importing)} importing',
    if (tally.cancelled > 0) '${formatCount(tally.cancelled)} cancelled',
    if (tally.expired > 0) '${formatCount(tally.expired)} expired',
    if (leftOut > 0) '${formatCount(leftOut)} left out',
  ]);
}

/// What the tally lines need besides the batches: the run each batch belongs
/// to (null for a batch of adopted rows; absent for one with no row here) and,
/// per run, the rows the app cancelled itself after a refusal at content
/// (`all`: limit, size or permission refusal; `failed`: the part the tally
/// adds to "failed").
/// [batchesRead] holds the batches [batchRuns] was read for: a listed batch
/// outside it is in no line until the next read covers it.
/// [unsentBatchRuns] holds, for every batch with a file still waiting here for
/// its bytes, the run the batch belongs to: a batch of a run that the server's
/// list does not hold yet keeps that run's count of files to cancel unknown.
class UploadTallyReads {
  const UploadTallyReads({
    required this.batchRuns,
    required this.selfCancelled,
    required this.batchesRead,
    this.unsentBatchRuns = const {},
    this.skippedUnsent = const {},
  });

  /// Per run, its files the library already had when they were picked: they
  /// were never sent, so no batch's tally counts them.
  final Map<String, int> skippedUnsent;

  final Map<String, String?> unsentBatchRuns;
  final Map<String, String?> batchRuns;
  final Map<String, ({int all, int failed})> selfCancelled;
  final Set<String> batchesRead;
}

/// One batch of no run of this device (an upload made elsewhere): its own
/// line.
class UploadBatchSummary {
  const UploadBatchSummary({
    required this.batchUuid,
    required this.title,
    required this.tallyLine,
    required this.importFailed,
    this.reviewBatchUuid,
  });

  final String batchUuid;
  final String title;
  final String? tallyLine;

  /// Its failed automatic imports; null while the server did not say.
  final int? importFailed;

  /// Its own uuid when files of it need review, else null.
  final String? reviewBatchUuid;
}

/// Whether this session can do network upload work right now.
enum UploadsAvailability {
  available,

  /// Offline: cached statuses only.
  offline,

  /// A different server or signed out: network features are paused.
  serverBlocked,

  /// The server hasn't answered on this connection yet (cached block, still
  /// loading, or nothing known about the server at all).
  cachedOnly,

  /// The server doesn't offer uploads.
  notAdvertised,
}

/// Blocked wins over offline, offline over the feature block's state.
UploadsAvailability uploadsAvailability({
  required bool offline,
  required ServerBlockedReason blocked,
  required AdvertisedFeature<UploadsFeature>? feature,
  bool featureLoading = false,
}) {
  if (blocked != ServerBlockedReason.none) {
    return UploadsAvailability.serverBlocked;
  }
  if (offline) return UploadsAvailability.offline;
  if (featureLoading || (feature != null && feature.fromCache)) {
    return UploadsAvailability.cachedOnly;
  }
  return feature == null
      ? UploadsAvailability.notAdvertised
      : UploadsAvailability.available;
}

/// One item row.
class UploadRow {
  const UploadRow({
    required this.itemUuid,
    required this.batchUuid,
    required this.displayName,
    required this.statusText,
    required this.detailText,
    required this.sizeText,
    required this.sending,
    required this.sentBytes,
    required this.totalBytes,
    required this.needsAttention,
    required this.offersCancel,
    required this.offersReselect,
    required this.offersReviewTags,
    required this.offersChildren,
    required this.canCancel,
    required this.canReselect,
    required this.canReviewTags,
    required this.canOpenChildren,
    required this.offersRetry,
    required this.canRetry,
  });

  /// A failed item the server will retry (see [serverRetryableCodes]).
  final bool offersRetry;
  final bool canRetry;

  final String itemUuid;
  final String batchUuid;
  final String displayName;
  final String statusText;
  final String? detailText;

  /// "3.0 MB of 10.0 MB" while sending, the size otherwise; null when the
  /// size is unknown and nothing is being sent.
  final String? sizeText;

  /// Bytes are on their way (show a progress bar).
  final bool sending;

  /// Null: unknown (not sending, or no progress reported yet).
  final int? sentBytes;

  /// Null: unknown.
  final int? totalBytes;

  /// Failed, refused, or waiting for the user.
  final bool needsAttention;

  final bool canCancel;

  /// "Reselect file to retry".
  final bool canReselect;
  final bool canReviewTags;

  /// An unpacked ZIP: its files can be listed.
  final bool canOpenChildren;

  /// The item's state offers the action (whatever the network): the page
  /// shows it, enabled by the matching `can…`.
  final bool offersCancel;
  final bool offersReselect;
  final bool offersReviewTags;
  final bool offersChildren;

  /// Sent / total in 0..1; null when either is unknown.
  double? get fraction {
    final sent = sentBytes, total = totalBytes;
    if (sent == null || total == null || total <= 0) return null;
    return (sent / total).clamp(0.0, 1.0);
  }
}

/// A file the page counts as cancelled: one that is, and one the user
/// cancelled whose server was not told yet (`cancelling`).
bool _countsCancelled(UploadItemState state) =>
    state == UploadItemState.cancelled || state == UploadItemState.cancelling;

/// How many items are in each group.
class UploadCounts {
  const UploadCounts({
    required this.total,
    required this.inProgress,
    this.waitingForFolder = 0,
    required this.readyForReview,
    required this.needsAttention,
    this.possibleDuplicates = 0,
    required this.done,
    required this.cancelled,
    required this.expired,
  });

  /// The groups of [byGroup], the top-level counts of the store, worded as
  /// each row is: a refused review needs attention and is not ready for
  /// review, and an adopted `on_other_device` row another device is sending
  /// ([otherDeviceSending], while [online]) does not need attention.
  factory UploadCounts.fromTopLevelCounts(
    Map<UploadGroup, int> byGroup, {
    required bool online,
    required Set<String> otherDeviceSending,
  }) {
    var total = 0, inProgress = 0, ready = 0, attention = 0;
    var done = 0, cancelled = 0, expired = 0, waitingForFolder = 0;
    var possibleDuplicates = 0;
    byGroup.forEach((group, n) {
      total += n;
      final UploadItemState state;
      final bool needsAttention;
      switch (group) {
        case WaitingForFolderUploads():
          waitingForFolder += n;
          return;
        case RefusedReviewUploads():
          attention += n;
          return;
        case OtherDeviceUploads(:final batchUuid):
          state = UploadItemState.onOtherDevice;
          needsAttention = !sentFromOtherDevice(
            state,
            bytesHere: false,
            online: online,
            batchSending: otherDeviceSending.contains(batchUuid),
          );
        case SameStateUploads(state: final same):
          state = same;
          needsAttention = UploadStateGroup.attention.contains(state);
      }
      if (needsAttention) attention += n;
      if (UploadStateGroup.inProgress.contains(state)) inProgress += n;
      if (state == UploadItemState.reviewReady) ready += n;
      if (state == UploadItemState.duplicateConflict) possibleDuplicates += n;
      if (UploadStateGroup.done.contains(state)) done += n;
      if (_countsCancelled(state)) cancelled += n;
      if (state == UploadItemState.expired) expired += n;
    });
    return UploadCounts(
      total: total,
      inProgress: inProgress,
      waitingForFolder: waitingForFolder,
      readyForReview: ready,
      needsAttention: attention,
      possibleDuplicates: possibleDuplicates,
      done: done,
      cancelled: cancelled,
      expired: expired,
    );
  }

  final int total;
  final int inProgress;

  /// Files that need their bytes from this device while their run waits for
  /// its folder: not in progress, nothing moves until the folder is picked.
  final int waitingForFolder;
  final int readyForReview;
  final int needsAttention;

  /// Those of [needsAttention] that may be in the library already.
  final int possibleDuplicates;
  final int done;
  final int cancelled;
  final int expired;

  /// "5 files · 2 in progress · 1 done"; empty groups left out.
  String get summaryText => [
    '${formatCount(total)} ${total == 1 ? 'file' : 'files'}',
    if (inProgress > 0) '${formatCount(inProgress)} in progress',
    if (waitingForFolder > 0)
      '${formatCount(waitingForFolder)} waiting for the folder',
    if (readyForReview > 0) '${formatCount(readyForReview)} ready for review',
    if (needsAttention > 0)
      '${formatCount(needsAttention)} '
          '${needsAttention == 1 ? 'needs' : 'need'} attention',
    if (done > 0) '${formatCount(done)} done',
    if (cancelled > 0) '${formatCount(cancelled)} cancelled',
    if (expired > 0) '${formatCount(expired)} expired',
  ].join(' · ');
}

/// One upload run: its own counts as its row holds them (each null until
/// known, never 0) and how many of its items are in each group.
class UploadRunSummary {
  UploadRunSummary(
    UploadRun run,
    Map<UploadItemState, int> byState, {
    this.tallyLine,
    this.importFailed,
    this.reviewBatchUuid,
    this.reviewBatchUuids = const [],
    int? tallyNeedBytes,
    int? tallyKept,
    this.waitingForServer = false,
  }) : runId = run.runId,
       label = run.label,
       state = run.state,
       filesFound = run.filesFound,
       bytesFound = run.bytesFound,
       filesPrepared = run.filesPrepared,
       alreadyOnServer = run.alreadyOnServer,
       leftOut = run.leftOut,
       notSentLimit = run.notSentLimit,
       rows = byState.values.fold(0, (a, b) => a + b),
       keptCount = tallyKept,
       waitingForBytes = UploadStateGroup.needsBytesHere.states.fold(
         0,
         (sum, state) => sum + (byState[state] ?? 0),
       ),
       nothingLeftToDo =
           run.state != UploadRunState.preparing &&
           run.state != UploadRunState.needsFolder &&
           !byState.entries.any(
             (e) => e.value > 0 && UploadRunStore.leftToDo(e.key),
           ) {
    final found = filesFound;
    final held = heldFiles;
    final prepared = filesPrepared ?? 0;
    final notAdded = found == null
        ? 0
        : found - (prepared > held ? prepared : held);
    final showsNotAdded =
        state == UploadRunState.cancelled ||
        (run.kind == UploadRunKind.files &&
            (state == UploadRunState.sending || state == UploadRunState.done));
    notAddedLine = !showsNotAdded || notAdded <= 0
        ? null
        : notAdded == 1
        ? '1 file was not added.'
        : '${formatCount(notAdded)} files were not added.';
    // Those prepared that need their bytes, from the server's tally beside
    // the line where it is known (rows here can lag it after a kill), else
    // from the run's own rows.
    final needBytes = tallyNeedBytes ?? waitingForBytes;
    filesLeft = found == null
        ? null
        : (notAdded < 0 ? 0 : notAdded) + needBytes;
    cancelCount = found == null || tallyNeedBytes == null
        ? null
        : (state == UploadRunState.preparing ||
                      state == UploadRunState.needsFolder
                  ? math.max(0, notAdded)
                  : 0) +
              tallyNeedBytes;
    nothingLeftToCancel =
        state == UploadRunState.done ||
        (state == UploadRunState.sending && nothingLeftToDo) ||
        ((state == UploadRunState.preparing ||
                state == UploadRunState.sending ||
                state == UploadRunState.needsFolder) &&
            cancelCount == 0);
  }

  /// The files the line's Cancel ends: those not prepared yet (while the run
  /// is preparing or waiting for its folder) plus those the server has
  /// queued or uploading (they will be cancelled). Null while
  /// unknown (the files found, or the tally of the run's batches), never 0.
  late final int? cancelCount;

  /// The files the line's Cancel keeps: the server's imported, skipped,
  /// already-on-server, needs-review, failed, waiting-to-check and importing
  /// groups. A file too large to send never reached the server and is not
  /// in it. Null while the tally is unknown, never 0.
  final int? keptCount;

  /// Cancel would end nothing: the run is done; or it is sending and has
  /// nothing left to do; or it is preparing, sending or waiting for its
  /// folder and [cancelCount] is 0. False while [cancelCount] is unknown.
  late final bool nothingLeftToCancel;

  /// The files that still need the folder: those not prepared yet and those
  /// whose bytes the server does not have; null while the files found are
  /// unknown.
  late final int? filesLeft;

  /// The state the run's line is worded from: a run with nothing left for
  /// this device to do reads as a finished one, whatever its stored state
  /// still says.
  late final String displayState =
      state == UploadRunState.sending && nothingLeftToDo
      ? UploadRunState.done
      : state;

  /// The files the run holds a row, a left-out or a known-on-server count for.
  late final int heldFiles = rows + (leftOut ?? 0) + (alreadyOnServer ?? 0);

  /// A run that holds fewer files than it found: how many were not added. It
  /// shows on a cancelled run, whatever ended it, and on an Add files run
  /// that is sending or done (a restart cut its preparation); null on a
  /// folder run that is not cancelled, on a run still preparing, and while
  /// the number is unknown.
  late final String? notAddedLine;

  /// The run waits for its folder to be chosen again: its line offers the
  /// pick.
  bool get offersFolderPick => state == UploadRunState.needsFolder;

  /// Nothing is left for this device to do: the run is not preparing nor
  /// waiting for its folder, and each of its files is finished or held for
  /// review on the server. Its line reads as a finished upload, also while
  /// its stored state still says `sending` (one held for review keeps the
  /// run active for the polling).
  final bool nothingLeftToDo;

  /// The run's line offers Cancel: it is not finished, and something is left
  /// for this device to do.
  bool get offersCancel =>
      state == UploadRunState.preparing ||
      (state == UploadRunState.sending && !nothingLeftToDo) ||
      state == UploadRunState.needsFolder;

  /// Its files that need their bytes from this device (the four states
  /// before the server has them).
  final int waitingForBytes;

  final String runId;
  final String label;
  final String state;
  final int? filesFound;
  final int? bytesFound;
  final int? filesPrepared;
  final int? alreadyOnServer;
  final int? leftOut;
  final int? notSentLimit;

  /// The run's rows of the local list, every state together.
  final int rows;

  /// Its files are held back until the server answers a failed known-files
  /// question (only while the run is preparing).
  final bool waitingForServer;

  /// "5,000 files · 4,812 imported · …": the tally of the run's batches and
  /// the run's own counts; null while it cannot be known.
  final String? tallyLine;

  /// Its failed automatic imports (the sum over its batches that say); null
  /// when none does.
  final int? importFailed;

  /// The run's oldest listed batch with files that need review; null when
  /// none.
  final String? reviewBatchUuid;

  /// The run's listed batches with files that need review, oldest first
  /// (equal times by batch uuid, which is the order this device made the
  /// batches: `OrderedBatchIds`, upload_batch_ids.dart): the batches whose
  /// counts the line's need-review figure adds up; empty when none. The first
  /// is [reviewBatchUuid].
  final List<String> reviewBatchUuids;

  /// The run's tally line and failed imports from [heldBatches] (its batches
  /// the list holds), the run's own [byState] counts and the self-cancelled
  /// rows [own] of the run.
  /// While no batch of the run is held and the server has taken a file of it
  /// past its bytes ([UploadStateGroup.pastTheirBytes]), the line is the file
  /// count alone, or null when that is unknown: the groups of the run's own
  /// rows would be partial. A run whose rows are all unsent keeps its own-rows
  /// line.
  /// [needBytes]: the files of the tally that still need their bytes
  /// (queued or partly received), null while the tally is not known or no
  /// batch of the run is read.
  /// [kept]: the files of the server's groups a Cancel keeps (see
  /// [keptCount]), null while the tally is unknown or no batch is read.
  /// [unseenBatches]: batches of the run with files waiting here that
  /// [heldBatches] does not hold: their files are in no tally, so [needBytes]
  /// is unknown while there is one.
  /// [skippedUnsent]: files in no batch's tally; [byState] leaves them out.
  static ({
    String? line,
    int? importFailed,
    List<String> reviewBatchUuids,
    int? needBytes,
    int? kept,
  })
  tallyOf(
    UploadRun run,
    Map<UploadItemState, int> byState,
    Iterable<UploadBatch> heldBatches,
    ({int all, int failed}) own, {
    Set<String> unseenBatches = const {},
    int skippedUnsent = 0,
  }) {
    var sum = const UploadTally(
      imported: 0,
      skipped: 0,
      needReview: 0,
      failed: 0,
      waitingToCheck: 0,
      queued: 0,
      uploading: 0,
      importing: 0,
      cancelled: 0,
      expired: 0,
    );
    int? importFailed;
    final toReview = <UploadBatch>[];
    var tallyKnown = true;
    for (final b in heldBatches) {
      final t = b.tally;
      if (t == null) {
        tallyKnown = false;
      } else {
        sum = sum + t;
        if (t.needReview > 0) toReview.add(b);
      }
      final failedImports = b.importFailed;
      if (failedImports != null) {
        importFailed = (importFailed ?? 0) + failedImports;
      }
    }
    toReview.sort((a, b) {
      final byTime = a.createdAt.compareTo(b.createdAt);
      return byTime != 0 ? byTime : a.batchUuid.compareTo(b.batchUuid);
    });
    final reviewBatchUuids = [for (final b in toReview) b.batchUuid];
    if (!tallyKnown) {
      return (
        line: null,
        importFailed: importFailed,
        reviewBatchUuids: reviewBatchUuids,
        needBytes: null,
        kept: null,
      );
    }
    // No batch of the run is read, yet the server has taken a file of it past
    // its bytes: a line of the run's own groups would list only some of them
    // as if they were the whole, so only the file count is shown.
    if (heldBatches.isEmpty &&
        byState.entries.any(
          (e) => e.value > 0 && UploadStateGroup.pastTheirBytes.contains(e.key),
        )) {
      return (
        line: tallyText(
          total: (byState[UploadItemState.expanded] ?? 0) > 0
              ? null
              : run.filesFound,
          tally: sum,
        ),
        importFailed: null,
        reviewBatchUuids: const [],
        needBytes: null,
        kept: null,
      );
    }
    // Files a Cancel ended before the server had them are in no batch's
    // tally: the run's own rows count them (never twice with the server's).
    // A file the user cancelled whose server was not told yet
    // (`cancelling`) counts as cancelled too. One the server had is still in
    // its tally as waiting for its bytes, beyond the run's own rows the
    // server holds that wait for them: it leaves that group. So does a row
    // this device ended as cancelled that the server's last tally does not
    // count as cancelled: a cancel the server answered after that read (one
    // it never had is left out by the bound below).
    final cancelling = byState[UploadItemState.cancelling] ?? 0;
    final serverCancelled = sum.cancelled - own.all;
    final heldCancelled =
        (byState[UploadItemState.cancelled] ?? 0) + cancelling;
    final cancelled = math.max(serverCancelled, heldCancelled);
    final waitingHeld = [
      for (final state in UploadStateGroup.heldUnsent.states)
        byState[state] ?? 0,
    ].fold(0, (a, b) => a + b);
    final endedHere =
        cancelling +
        math.max<int>(
          0,
          (byState[UploadItemState.cancelled] ?? 0) -
              math.max<int>(0, serverCancelled),
        );
    final cancellingHeld = math.min(
      endedHere,
      math.max(0, sum.queued + sum.uploading - waitingHeld),
    );
    final fromQueued = math.min(cancellingHeld, sum.queued);
    // A file this device holds back for the person (its file changed, or can
    // no longer be opened) is still queued on the server: the line names it
    // as the header does. A needs_reselect file of a run waiting for its
    // folder is the folder's (the header's "waiting for the folder"; the line
    // above asks for the folder) and stays queued. Bounded by what the
    // server's tally still holds after the cancel correction, less the run's
    // other waiting files: as in the cancel correction, they keep their place
    // in the server's queued and uploading figures first. A held file whose
    // batch the list does not hold yet reads queued until the list's next read.
    final heldForPerson =
        (byState[UploadItemState.sourceChanged] ?? 0) +
        (run.state == UploadRunState.needsFolder
            ? 0
            : byState[UploadItemState.needsReselect] ?? 0);
    final queuedLeft = math.max(0, sum.queued - fromQueued);
    final uploadingLeft = math.max(
      0,
      sum.uploading - (cancellingHeld - fromQueued),
    );
    final needAttention = math.min(
      heldForPerson,
      math.max(0, queuedLeft + uploadingLeft - (waitingHeld - heldForPerson)),
    );
    final attentionFromQueued = math.min(needAttention, queuedLeft);
    final tally = UploadTally(
      imported: sum.imported,
      skipped: sum.skipped + (run.alreadyOnServer ?? 0) + skippedUnsent,
      needReview: sum.needReview,
      failed: sum.failed + own.failed,
      waitingToCheck: sum.waitingToCheck,
      queued:
          queuedLeft -
          attentionFromQueued +
          (byState[UploadItemState.allocating] ?? 0),
      uploading: uploadingLeft - (needAttention - attentionFromQueued),
      importing: sum.importing,
      cancelled: cancelled < 0 ? 0 : cancelled,
      expired: sum.expired,
    );
    return (
      line: tallyText(
        // A run holding an unpacked archive counts the archive, not its
        // tracks: its own file count is left out.
        total: (byState[UploadItemState.expanded] ?? 0) > 0
            ? null
            : run.filesFound,
        tally: tally,
        leftOut: run.leftOut ?? 0,
        needAttention: needAttention,
      ),
      importFailed: importFailed,
      reviewBatchUuids: reviewBatchUuids,
      // No batch of the run read yet: the sum is of nothing, not of zero
      // files that need their bytes; the run's own rows count them.
      needBytes: heldBatches.isEmpty || unseenBatches.isNotEmpty
          ? null
          : tally.queued + tally.uploading + needAttention,
      kept: heldBatches.isEmpty
          ? null
          : sum.imported +
                tally.skipped +
                sum.needReview +
                sum.failed +
                sum.waitingToCheck +
                sum.importing,
    );
  }
}

class UploadsOverview {
  const UploadsOverview({
    required this.availability,
    required this.counts,
    this.runs = const [],
    this.otherBatches = const [],
    this.otherDeviceSending = const {},
    this.transfersPaused = false,
  });

  /// The header's counts come from [topLevelCounts] alone; the page's rows
  /// are read a page at a time and worded by [rowFor].
  factory UploadsOverview.of({
    required UploadsAvailability availability,

    /// The batches another device is sending (the upload manager's).
    Set<String> otherDeviceSending = const {},

    /// Nothing can move now although the page is available (e.g. the server
    /// check failed): rows read Paused.
    bool transfersPaused = false,

    /// The store's top-level counts (its derived group keys): the header's
    /// counts.
    Map<UploadGroup, int> topLevelCounts = const {},

    /// Run id to last state to count (the store's grouped query), and the run
    /// rows: each run's own line.
    Map<String, Map<UploadItemState, int>>? runCounts,
    List<UploadRun> runs = const [],

    /// The server's latest summary per batch and what the tally lines read
    /// besides them; without [tallyReads] no tally line is made.
    Map<String, UploadBatch> batches = const {},
    UploadTallyReads? tallyReads,

    /// The ids of the runs whose files wait for the server to answer.
    Set<String> runsWaitingForServer = const {},
  }) {
    final online =
        availability == UploadsAvailability.available && !transfersPaused;
    return UploadsOverview(
      availability: availability,
      otherDeviceSending: otherDeviceSending,
      transfersPaused: transfersPaused,
      runs: [
        // Newest first, as the other devices' lines are; equal times keep
        // the run id order.
        for (final r in [...runs]..sort(_newestRunFirst))
          _runSummary(
            r,
            runCounts,
            batches,
            tallyReads,
            runsWaitingForServer.contains(r.runId),
          ),
      ],
      otherBatches: _otherBatches(batches, tallyReads),
      counts: UploadCounts.fromTopLevelCounts(
        topLevelCounts,
        online: online,
        otherDeviceSending: otherDeviceSending,
      ),
    );
  }

  static int _newestRunFirst(UploadRun a, UploadRun b) {
    final byTime = b.createdAt.compareTo(a.createdAt);
    return byTime != 0 ? byTime : a.runId.compareTo(b.runId);
  }

  static UploadRunSummary _runSummary(
    UploadRun run,
    Map<String, Map<UploadItemState, int>>? runCounts,
    Map<String, UploadBatch> batches,
    UploadTallyReads? reads,
    bool waitingForServer,
  ) {
    final byState = runCounts?[run.runId] ?? const <UploadItemState, int>{};
    if (reads == null) {
      return UploadRunSummary(run, byState, waitingForServer: waitingForServer);
    }
    final held = [
      for (final b in batches.values)
        if (reads.batchesRead.contains(b.batchUuid) &&
            reads.batchRuns[b.batchUuid] == run.runId)
          b,
    ];
    final heldIds = {for (final b in held) b.batchUuid};
    final skippedUnsent = reads.skippedUnsent[run.runId] ?? 0;
    const skipped = UploadItemState.duplicate;
    final tally = UploadRunSummary.tallyOf(
      run,
      {...byState, skipped: (byState[skipped] ?? 0) - skippedUnsent},
      held,
      reads.selfCancelled[run.runId] ?? (all: 0, failed: 0),
      unseenBatches: {
        for (final e in reads.unsentBatchRuns.entries)
          if (e.value == run.runId && !heldIds.contains(e.key)) e.key,
      },
      skippedUnsent: skippedUnsent,
    );
    return UploadRunSummary(
      run,
      byState,
      tallyLine: tally.line,
      importFailed: tally.importFailed,
      reviewBatchUuid: tally.reviewBatchUuids.firstOrNull,
      reviewBatchUuids: tally.reviewBatchUuids,
      tallyNeedBytes: tally.needBytes,
      tallyKept: tally.kept,
      waitingForServer: waitingForServer,
    );
  }

  /// The listed batches of no run of this device, newest first, equal times
  /// by batch id (the later one first).
  static List<UploadBatchSummary> _otherBatches(
    Map<String, UploadBatch> batches,
    UploadTallyReads? reads,
  ) {
    if (reads == null) return const [];
    final others =
        [
          for (final b in batches.values)
            if (reads.batchesRead.contains(b.batchUuid) &&
                reads.batchRuns[b.batchUuid] == null &&
                b.tally != null)
              b,
        ]..sort((a, b) {
          final byTime = b.createdAt.compareTo(a.createdAt);
          return byTime != 0 ? byTime : b.batchUuid.compareTo(a.batchUuid);
        });
    return [
      for (final b in others)
        UploadBatchSummary(
          batchUuid: b.batchUuid,
          title: b.label ?? 'Other upload',
          tallyLine: tallyText(total: b.tally!.total, tally: b.tally!),
          importFailed: b.importFailed,
          reviewBatchUuid: b.tally!.needReview > 0 ? b.batchUuid : null,
        ),
    ];
  }

  /// The row of one intent of the list, under this overview's availability.
  /// [progressBytes]: bytes sent so far while sending; null while unknown (a
  /// sending row listens to its own transfer's progress).
  UploadRow rowFor(UploadIntentRecord intent, {int? progressBytes}) => _row(
    intent,
    progressBytes,
    intent.lastErrorRetryable,
    online: availability == UploadsAvailability.available && !transfersPaused,
    otherDeviceSending: otherDeviceSending,
    waitsForFolder: runs.any(
      (r) => r.runId == intent.runId && r.state == UploadRunState.needsFolder,
    ),
  );

  static UploadRow _row(
    UploadIntentRecord i,
    int? progressBytes,
    bool? serverRetryable, {
    required bool online,
    required Set<String> otherDeviceSending,
    required bool waitsForFolder,
  }) {
    final state = i.state;
    // Its run waits for the folder pick, which covers this file.
    final forFolder =
        waitsForFolder && UploadStateGroup.needsBytesHere.contains(state);
    // An adopted row whose bytes another device is sending.
    final fromOtherDevice = sentFromOtherDevice(
      state,
      bytesHere: i.bytesOnThisDevice,
      online: online,
      batchSending: otherDeviceSending.contains(i.batchUuid),
    );
    // The server's Retry of a lost received file waits for the bytes again,
    // which this device can't send without them.
    final needsBytesHere = i.lastErrorCode == 'upload_source_missing';
    final offersRetry =
        state == UploadItemState.failed &&
        (serverRetryable ?? serverRetryableCodes.contains(i.lastErrorCode)) &&
        (!needsBytesHere || i.bytesOnThisDevice);
    final texts = uploadItemTexts(
      state,
      errorCode: i.lastErrorCode,
      bytesHere: i.bytesOnThisDevice,
      paused: !online,
      fromOtherDevice: fromOtherDevice,
      retryOffered: offersRetry && online,
      displayName: i.displayName,
    );
    // Without network nothing is moving, whatever state was last stored.
    final sending =
        online &&
        (state == UploadItemState.transferring ||
            state == UploadItemState.receiving);
    final sent = sending ? progressBytes : null;
    final total = i.expectedLength;
    final offersCancel = UploadStateGroup.cancellable.contains(state);
    final offersReselect =
        !forFolder &&
        (state == UploadItemState.needsReselect ||
            state == UploadItemState.sourceChanged);
    final offersReviewTags = offersReview(state, i.lastErrorCode);
    final offersChildren = state == UploadItemState.expanded;
    return UploadRow(
      itemUuid: i.itemUuid,
      batchUuid: i.batchUuid,
      displayName: i.displayName,
      statusText: forFolder ? waitingForFolderText : texts.status,
      detailText: forFolder ? null : texts.detail,
      sizeText: switch ((sent, total)) {
        (final s?, final t?) => '${formatBytes(s)} of ${formatBytes(t)}',
        (final s?, null) => '${formatBytes(s)} sent',
        (null, final t?) => formatBytes(t),
        _ => null,
      },
      sending: sending,
      sentBytes: sent,
      totalBytes: total,
      needsAttention:
          !fromOtherDevice && needsUserAttention(state, i.lastErrorCode),
      offersCancel: offersCancel,
      offersReselect: offersReselect,
      offersReviewTags: offersReviewTags,
      offersChildren: offersChildren,
      // Cancel is written here first and the server told when it is back,
      // so it works while nothing can be sent.
      canCancel: offersCancel,
      canReselect: offersReselect && online,
      canReviewTags: offersReviewTags && online,
      canOpenChildren: offersChildren && online,
      offersRetry: offersRetry,
      canRetry: offersRetry && online,
    );
  }

  final UploadsAvailability availability;

  /// The batches another device is sending (the upload manager's).
  final Set<String> otherDeviceSending;

  /// Nothing can move now although the page is available.
  final bool transfersPaused;
  final UploadCounts counts;

  /// Each run with its own counts; empty when not given.
  final List<UploadRunSummary> runs;

  /// The batches of no run of this device, newest first; empty while the
  /// tally reads are not there.
  final List<UploadBatchSummary> otherBatches;

  bool get canAddFiles => networkActionsEnabled;

  /// Network actions (send, cancel, review, list an archive) are on.
  bool get networkActionsEnabled =>
      availability == UploadsAvailability.available;

  /// Actions that need the server (retry, review, confirm, list an archive)
  /// are on: network actions are on and nothing is paused.
  bool get serverActionsEnabled => networkActionsEnabled && !transfersPaused;

  /// Why the actions that need the server are off, or null when they are on.
  String? get actionsOffText =>
      unavailableText ??
      (transfersPaused ? "Can't reach your server right now." : null);

  /// Why network actions are off (the disabled actions' explanation), or
  /// null when they are on.
  String? get unavailableText => switch (availability) {
    UploadsAvailability.available => null,
    UploadsAvailability.offline => unavailableOfflineMessage,
    UploadsAvailability.serverBlocked =>
      'Unavailable while network features are paused',
    UploadsAvailability.cachedOnly => 'Waiting for the server to answer',
    UploadsAvailability.notAdvertised => "This server doesn't offer uploads",
  };
}
