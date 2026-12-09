import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/uploads/upload_cancel_text.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show FolderWalkResult;
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/ui/uploads/upload_children_page.dart';
import 'package:frontend/ui/uploads/upload_explained.dart';
import 'package:frontend/ui/uploads/upload_folder_sheet.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/uploads/uploads_controller.dart';
import 'package:frontend/ui/widgets/offline_banner.dart';
import 'package:frontend/ui/widgets/server_blocked_banner.dart';

/// The Uploads page (`SessionDestination.uploads`).
/// Renders only what [UploadsControls] says and forwards every input to it.
class UploadsPage extends ConsumerStatefulWidget {
  const UploadsPage({super.key});

  @override
  ConsumerState<UploadsPage> createState() => _UploadsPageState();
}

class _UploadsPageState extends ConsumerState<UploadsPage> {
  late final UploadsControls _controls;
  late final AppLifecycleListener _lifecycle;
  late bool _reportedVisible;

  /// On screen: a window that lost focus (inactive) still counts.
  static bool _isForeground(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    _controls = ref.read(uploadsControllerFactoryProvider)();
    _reportedVisible = _isForeground(WidgetsBinding.instance.lifecycleState);
    _controls.setPageVisible(_reportedVisible);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final visible = _isForeground(state);
        if (visible == _reportedVisible) return;
        _reportedVisible = visible;
        _controls.setPageVisible(visible);
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _controls.dispose();
    super.dispose();
  }

  void _reviewTags(UploadRow row) {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              UploadReviewPage(batchUuid: row.batchUuid, startAt: row.itemUuid),
        ),
      ),
    );
  }

  /// The files that need review of [batchUuid] and then of [more] (no start
  /// item: exactly those).
  void _reviewBatch(
    String batchUuid, {
    List<String> more = const [],
    String? runId,
  }) {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => UploadReviewPage(
            batchUuid: batchUuid,
            moreBatches: more,
            runId: runId,
          ),
        ),
      ),
    );
  }

  /// Add folder's and Choose folder's `confirm`: the sheet, Upload true,
  /// Cancel and a dismissal false. It follows the controls so its switch
  /// shows the setting after a tap.
  Future<bool> _confirmFolder(
    FolderWalkResult result,
    String folderName,
    bool notThisUploadsFolder,
  ) async {
    if (!mounted) return false;
    final answer = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _controls,
        builder: (_, _) => UploadFolderSheet(
          result: result,
          folderName: folderName,
          notThisUploadsFolder: notThisUploadsFolder,
          importWithoutReview: _controls.importWithoutReview,
          onSwitch: _controls.setImportWithoutReview,
          onUpload: () => Navigator.of(sheetContext).pop(true),
          onCancel: () => Navigator.of(sheetContext).pop(false),
        ),
      ),
    );
    return answer ?? false;
  }

  /// A run's Cancel asks first. The box follows the controls, so its numbers
  /// are the page's while it is open; it closes itself when the run leaves
  /// the page or can no longer be cancelled. What is unfinished when
  /// "Cancel upload" is pressed is cancelled.
  Future<void> _confirmCancelRun(String runId) async {
    if (!mounted) return;
    _controls.refreshForCancelBox();
    var closing = false;
    final answer = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controls,
        builder: (boxContext, _) {
          UploadRunLine? line;
          for (final run in _controls.runs) {
            if (run.runId == runId) line = run;
          }
          if (line == null ||
              (!line.offersCancel && !line.nothingLeftToCancel)) {
            // Only the box's own route is closed, and only while it is still
            // on top: a box a button or a dismissal already closed is going,
            // and a pop then would remove the route beneath it.
            final box = ModalRoute.of(boxContext);
            if (!closing && box != null && box.isCurrent) {
              closing = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (box.isCurrent) box.navigator?.pop(false);
              });
            }
            return const SizedBox.shrink();
          }
          if (line.nothingLeftToCancel) {
            return AlertDialog(
              title: const Text(cancelRunTitle),
              content: const Text(cancelRunNothingLeftText),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text(cancelRunCloseLabel),
                ),
              ],
            );
          }
          return AlertDialog(
            title: const Text(cancelRunTitle),
            content: Text(
              cancelRunBoxText(
                toCancel: line.cancelCount,
                kept: line.keptCount,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text(cancelRunKeepLabel),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text(cancelRunConfirmLabel),
              ),
            ],
          );
        },
      ),
    );
    if (answer == true) await _controls.cancelRun(runId);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Uploads')),
    body: ListenableBuilder(
      listenable: _controls,
      builder: (context, _) {
        final overview = _controls.overview;
        if (overview == null) {
          return const Center(child: CircularProgressIndicator());
        }
        // The header is the list's first item; each row is built when it is
        // shown and reads its own page.
        final count = _controls.rowCount;
        final rowsFailed = _controls.rowsFailed;
        // The header, then each run's line, then the rows.
        final runs = _controls.runs;
        final others = _controls.otherBatches;
        final lead = 1 + runs.length + others.length;
        return ListView.builder(
          // "No uploads yet." only when no line of a run or batch is shown.
          itemCount: rowsFailed
              ? lead + 1
              : count == null
              ? lead
              : (count == 0 ? (lead == 1 ? 2 : lead) : count + lead),
          itemBuilder: (context, i) {
            if (i > 0 && i <= runs.length) {
              final run = runs[i - 1];
              return _TallyLine(
                key: ValueKey('upload-run-${run.runId}'),
                overview: overview,
                runId: run.runId,
                title: run.label,
                line: run.line,
                tally: run.tally,
                importFailed: run.importFailed,
                reviewBatchUuid: run.reviewBatchUuid,
                offersCancel: run.offersCancel,
                offersFolderPick: run.offersFolderPick,
                adding: _controls.adding,
                onCancel: () => _confirmCancelRun(run.runId),
                onChooseFolder: () => _controls.chooseFolderAgain(
                  run.runId,
                  confirm: _confirmFolder,
                ),
                retrying: _controls.retryingImports(runId: run.runId),
                onTryAgain: () =>
                    _controls.retryFailedImports(runId: run.runId),
                onReview: (first) => _reviewBatch(
                  first,
                  more: [
                    for (final b in run.reviewBatchUuids)
                      if (b != first) b,
                  ],
                  runId: run.runId,
                ),
              );
            }
            if (i > 0 && i < lead) {
              final batch = others[i - 1 - runs.length];
              return _TallyLine(
                key: ValueKey('upload-batch-${batch.batchUuid}'),
                overview: overview,
                runId: null,
                title: batch.title,
                line: null,
                tally: batch.tally,
                importFailed: batch.importFailed,
                reviewBatchUuid: batch.reviewBatchUuid,
                offersCancel: false,
                offersFolderPick: false,
                adding: _controls.adding,
                onCancel: () {},
                onChooseFolder: () {},
                retrying: _controls.retryingImports(batchUuid: batch.batchUuid),
                onTryAgain: () =>
                    _controls.retryFailedImports(batchUuid: batch.batchUuid),
                onReview: _reviewBatch,
              );
            }
            if (i == 0) {
              return _Header(
                overview: overview,
                hasRows: (count ?? 0) > 0,
                adding: _controls.adding,
                folderWalk: _controls.folderWalk,
                onStopFolderWalk: _controls.stopFolderWalk,
                notice: _controls.notice,
                usageText: _controls.usageText,
                waitingToCheckLine: _controls.waitingToCheckLine,
                serverBusyLine: _controls.serverBusyLine,
                importWithoutReview: _controls.importWithoutReview,
                onImportWithoutReview: _controls.setImportWithoutReview,
                offersAddFolder: _controls.offersAddFolder,
                onAdd: _controls.addFiles,
                onAddFolder: () => _controls.addFolder(confirm: _confirmFolder),
                onDismiss: _controls.dismissNotice,
              );
            }
            if (rowsFailed) {
              return const Padding(
                padding: EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    "Couldn't read the list of uploads on this device.",
                  ),
                ),
              );
            }
            if (count == 0) {
              return const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: Text('No uploads yet.')),
              );
            }
            return _RowSlot(
              key: ValueKey('upload-slot-${i - lead}'),
              controls: _controls,
              index: i - lead,
              builder: (row) => _UploadRowTile(
                row: row,
                overview: overview,
                progressOf: _controls.progressOf,
                onCancel: () => _controls.cancel(row.itemUuid),
                onReselect: () => _controls.reselect(row.itemUuid),
                onRetry: () => _controls.retry(row.itemUuid),
                onReviewTags: () => _reviewTags(row),
                onShowFiles: () {
                  unawaited(
                    _controls.loadChildren(row.batchUuid, row.itemUuid),
                  );
                  unawaited(
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => UploadChildrenPage(
                          controls: _controls,
                          parent: row,
                        ),
                      ),
                    ),
                  );
                },
              ),
            );
          },
        );
      },
    ),
  );
}

/// One run or one batch of another device: its title, its line (never a
/// path), its tally and, where they apply, Cancel, Try again and Review tags.
class _TallyLine extends StatelessWidget {
  const _TallyLine({
    super.key,
    required this.overview,
    required this.runId,
    required this.title,
    required this.line,
    required this.tally,
    required this.importFailed,
    required this.reviewBatchUuid,
    required this.offersCancel,
    required this.offersFolderPick,
    required this.adding,
    required this.onCancel,
    required this.onChooseFolder,
    required this.retrying,
    required this.onTryAgain,
    required this.onReview,
  });

  final UploadsOverview overview;

  /// Null for a batch of another device.
  final String? runId;
  final String title;
  final String? line;
  final String? tally;
  final int? importFailed;
  final String? reviewBatchUuid;
  final bool offersCancel;
  final bool offersFolderPick;
  final bool adding;
  final VoidCallback onCancel;
  final VoidCallback onChooseFolder;

  /// This line's own Try again is being sent.
  final bool retrying;
  final VoidCallback onTryAgain;
  final void Function(String batchUuid) onReview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final line = this.line;
    final tally = this.tally;
    final failed = importFailed;
    final review = reviewBatchUuid;
    final enabled = overview.serverActionsEnabled;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                if (line != null) Text(line, style: theme.textTheme.bodySmall),
                if (tally != null)
                  Text(tally, style: theme.textTheme.bodySmall),
                if ((failed != null && failed > 0) || review != null)
                  Wrap(
                    spacing: 8,
                    children: [
                      if (review != null)
                        explainedWhenOff(
                          overview,
                          TextButton(
                            onPressed: enabled ? () => onReview(review) : null,
                            child: const Text('Review tags'),
                          ),
                        ),
                      if (failed != null && failed > 0)
                        explainedWhenOff(
                          overview,
                          TextButton(
                            onPressed: enabled && !retrying ? onTryAgain : null,
                            child: Text('Try again (${formatCount(failed)})'),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          if (offersCancel)
            TextButton(onPressed: onCancel, child: const Text('Cancel')),
          if (offersFolderPick)
            // Whatever the network: the folder is read from this device.
            TextButton(
              key: ValueKey('choose-folder-$runId'),
              onPressed: adding ? null : onChooseFolder,
              child: const Text('Choose folder'),
            ),
        ],
      ),
    );
  }
}

/// One place in the list. While it is mounted its page is listened to; its
/// row is the page's, or a placeholder of the row's height while the page is
/// not loaded yet.
class _RowSlot extends StatefulWidget {
  const _RowSlot({
    super.key,
    required this.controls,
    required this.index,
    required this.builder,
  });
  final UploadsControls controls;
  final int index;
  final Widget Function(UploadRow row) builder;

  @override
  State<_RowSlot> createState() => _RowSlotState();
}

class _RowSlotState extends State<_RowSlot> {
  late final UploadsControls _controls = widget.controls;
  late final int _index = widget.index;

  @override
  void initState() {
    super.initState();
    _controls.rowShown(_index);
  }

  @override
  void dispose() {
    _controls.rowHidden(_index);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = _controls.rowAt(_index);
    return row == null ? const SizedBox(height: 72) : widget.builder(row);
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.overview,
    required this.hasRows,
    required this.adding,
    required this.folderWalk,
    required this.onStopFolderWalk,
    required this.notice,
    required this.usageText,
    required this.waitingToCheckLine,
    required this.serverBusyLine,
    required this.importWithoutReview,
    required this.onImportWithoutReview,
    required this.offersAddFolder,
    required this.onAdd,
    required this.onAddFolder,
    required this.onDismiss,
  });
  final UploadsOverview overview;
  final bool hasRows;
  final bool adding;
  final ({String folderName, int? audioFound})? folderWalk;
  final VoidCallback onStopFolderWalk;
  final UploadsNotice? notice;
  final String? usageText;
  final String? waitingToCheckLine;
  final String? serverBusyLine;
  final bool importWithoutReview;
  final ValueChanged<bool> onImportWithoutReview;
  final bool offersAddFolder;
  final VoidCallback onAdd;
  final VoidCallback onAddFolder;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium;
    final notice = this.notice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        switch (overview.availability) {
          UploadsAvailability.serverBlocked => const ServerBlockedBanner(),
          UploadsAvailability.offline => const OfflineBanner(),
          UploadsAvailability.cachedOnly ||
          UploadsAvailability.notAdvertised => Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(overview.unavailableText!, style: style),
          ),
          UploadsAvailability.available => const SizedBox.shrink(),
        },
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 16,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  explainedByAvailability(
                    overview,
                    FilledButton(
                      onPressed: overview.canAddFiles && !adding ? onAdd : null,
                      child: Text(
                        adding && folderWalk == null
                            ? 'Adding files…'
                            : 'Add files',
                      ),
                    ),
                  ),
                  if (offersAddFolder)
                    explainedByAvailability(
                      overview,
                      FilledButton(
                        key: const ValueKey('add-folder'),
                        onPressed: overview.canAddFiles && !adding
                            ? onAddFolder
                            : null,
                        child: const Text('Add folder'),
                      ),
                    ),
                  // Never wider than the page: the label wraps at a large
                  // text size.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width - 32,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Switch(
                          key: const ValueKey('import-without-review'),
                          value: importWithoutReview,
                          onChanged: onImportWithoutReview,
                        ),
                        const SizedBox(width: 8),
                        const Flexible(child: Text('Import without review')),
                      ],
                    ),
                  ),
                ],
              ),
              if (folderWalk != null)
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        (folderWalk!.audioFound ?? 0) == 0
                            ? 'Looking for audio files in '
                                  '${folderWalk!.folderName}…'
                            : 'Looking for audio files in '
                                  '${folderWalk!.folderName}: '
                                  '${formatCount(folderWalk!.audioFound!)} '
                                  'found',
                        key: const ValueKey('folder-walk-line'),
                        style: style,
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      key: const ValueKey('stop-folder-walk'),
                      onPressed: onStopFolderWalk,
                      child: const Text('Stop'),
                    ),
                  ],
                ),
              if (hasRows) ...[
                const SizedBox(height: 8),
                Text(overview.counts.summaryText, style: style),
              ],
              if (usageText != null) Text(usageText!, style: style),
              if (waitingToCheckLine != null)
                Text(waitingToCheckLine!, style: style),
              if (serverBusyLine != null) Text(serverBusyLine!, style: style),
            ],
          ),
        ),
        if (notice != null)
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(notice.title, style: style),
                        for (final line in notice.lines)
                          Text(
                            line,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, semanticLabel: 'Dismiss'),
                    tooltip: 'Dismiss',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: onDismiss,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// One upload row. While its bytes are on their way it listens to its own
/// transfer's progress ([UploadsControls.progressOf]) and rebuilds alone: a
/// chunk of this transfer touches neither the page nor any other row.
class _UploadRowTile extends StatelessWidget {
  _UploadRowTile({
    required this.row,
    required this.overview,
    required this.progressOf,
    required this.onCancel,
    required this.onReselect,
    required this.onRetry,
    required this.onReviewTags,
    required this.onShowFiles,
  }) : super(key: ValueKey('upload-row-${row.itemUuid}'));

  final UploadRow row;
  final UploadsOverview overview;
  final ValueListenable<int?> Function(String itemUuid) progressOf;
  final VoidCallback onCancel;
  final VoidCallback onReselect;
  final VoidCallback onRetry;
  final VoidCallback onReviewTags;
  final VoidCallback onShowFiles;

  @override
  Widget build(BuildContext context) {
    if (!row.sending) return _body(context, null);
    return ValueListenableBuilder<int?>(
      valueListenable: progressOf(row.itemUuid),
      builder: (context, sent, _) => _body(context, sent),
    );
  }

  /// [sent]: the bytes this transfer has sent; null while unknown.
  Widget _body(BuildContext context, int? sent) {
    final theme = Theme.of(context);
    final total = row.totalBytes;
    final sizeText = sent == null
        ? row.sizeText
        : total == null
        ? '${formatBytes(sent)} sent'
        : '${formatBytes(sent)} of ${formatBytes(total)}';
    final fraction = sent == null || total == null || total <= 0
        ? null
        : (sent / total).clamp(0.0, 1.0);
    final status = sizeText == null
        ? row.statusText
        : '${row.statusText} · $sizeText';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tooltip(
                      message: row.displayName,
                      child: Text(
                        row.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge,
                      ),
                    ),
                    Text(status, style: theme.textTheme.bodySmall),
                    if (row.detailText != null)
                      Text(
                        row.detailText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: row.needsAttention
                              ? theme.colorScheme.error
                              : null,
                        ),
                      ),
                  ],
                ),
              ),
              if (row.offersCancel)
                // Not explained by the availability: a cancel works while
                // nothing can be sent.
                IconButton(
                  icon: Icon(
                    Icons.close,
                    semanticLabel: 'Cancel ${row.displayName}',
                  ),
                  tooltip: 'Cancel upload',
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: row.canCancel ? onCancel : null,
                ),
            ],
          ),
          if (row.sending)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(
                value: fraction,
                semanticsLabel: 'Upload progress for ${row.displayName}',
              ),
            ),
          if (row.offersReviewTags ||
              row.offersReselect ||
              row.offersRetry ||
              row.offersChildren)
            Wrap(
              spacing: 8,
              children: [
                if (row.offersReviewTags)
                  explainedWhenOff(
                    overview,
                    TextButton(
                      onPressed: row.canReviewTags ? onReviewTags : null,
                      child: Text(
                        'Review tags',
                        semanticsLabel: 'Review tags for ${row.displayName}',
                      ),
                    ),
                  ),
                if (row.offersReselect)
                  explainedWhenOff(
                    overview,
                    TextButton(
                      onPressed: row.canReselect ? onReselect : null,
                      child: Text(
                        'Reselect file',
                        semanticsLabel: 'Reselect file for ${row.displayName}',
                      ),
                    ),
                  ),
                if (row.offersRetry)
                  explainedWhenOff(
                    overview,
                    TextButton(
                      onPressed: row.canRetry ? onRetry : null,
                      child: Text(
                        'Retry',
                        semanticsLabel: 'Retry ${row.displayName}',
                      ),
                    ),
                  ),
                if (row.offersChildren)
                  explainedWhenOff(
                    overview,
                    TextButton(
                      onPressed: row.canOpenChildren ? onShowFiles : null,
                      child: Text(
                        'Show files',
                        semanticsLabel: 'Show files in ${row.displayName}',
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
