import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/count_text.dart' show formatCount;
import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show FolderWalkResult;
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show UploadIntentRecord;
import 'package:frontend/services/uploads/upload_manager.dart'
    show uploadManagerProvider;
import 'package:frontend/services/uploads/upload_source.dart'
    show UploadSourceUnavailable;
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_types.dart'
    show
        LeftOutReason,
        ReselectOutcome,
        UploadIntentMissing,
        UploadsUnavailable,
        isBatchForgotten;
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:path/path.dart' as p;

/// How many rows the Uploads list reads at once; the list keeps only the
/// pages it has shown.
const uploadsListPageSize = 100;

/// A message for the user after Add files or a reselect.
@immutable
class UploadsNotice {
  const UploadsNotice(this.title, [this.lines = const []]);
  final String title;

  /// One line per file ("name: reason").
  final List<String> lines;
}

/// One upload run as the page shows it: its label, its line (never a path)
/// and whether its Cancel is offered.
@immutable
class UploadRunLine {
  const UploadRunLine({
    required this.runId,
    required this.label,
    required this.line,
    required this.offersCancel,
    this.tally,
    this.importFailed,
    this.reviewBatchUuid,
    this.reviewBatchUuids = const [],
    this.offersFolderPick = false,
    this.cancelCount,
    this.keptCount,
    this.nothingLeftToCancel = false,
  });
  final String runId;
  final String label;

  /// The run waits for its folder: "Choose folder" is offered.
  final bool offersFolderPick;

  /// Null: the run has no line to show.
  final String? line;

  final bool offersCancel;

  /// "5,000 files · 4,812 imported · …"; null while it cannot be known.
  final String? tally;

  /// Its failed automatic imports; null while unknown.
  final int? importFailed;

  /// The batch "Review tags" opens (its files that need review); null when
  /// none.
  final String? reviewBatchUuid;

  /// The batches Review tags on this line goes through, oldest first; the
  /// first is [reviewBatchUuid].
  final List<String> reviewBatchUuids;

  /// The files the run's Cancel ends; null while unknown, never 0.
  final int? cancelCount;

  /// The files the run's Cancel keeps; null while unknown, never 0.
  final int? keptCount;

  /// Cancel would end nothing.
  final bool nothingLeftToCancel;
}

/// One batch of no run of this device (an upload made elsewhere) as the page
/// shows it.
@immutable
class UploadBatchLine {
  const UploadBatchLine({
    required this.batchUuid,
    required this.title,
    required this.tally,
    required this.importFailed,
    required this.reviewBatchUuid,
  });
  final String batchUuid;
  final String title;
  final String? tally;
  final int? importFailed;
  final String? reviewBatchUuid;
}

/// The child list of one unpacked ZIP.
sealed class ChildListState {
  const ChildListState();
}

class ChildListLoading extends ChildListState {
  const ChildListLoading();
}

class ChildListFailed extends ChildListState {
  const ChildListFailed();
}

/// The server no longer keeps the archive's record (its retention ended).
class ChildListGone extends ChildListState {
  const ChildListGone();

  /// What the page says instead of the list.
  String get text => archiveFileListGoneText;
}

class ChildListLoaded extends ChildListState {
  const ChildListLoaded(this.children);
  final ZipChildren children;
}

/// The Uploads page's input and presentation state.
/// Page-scoped: created when the page opens, disposed when it closes.
/// Transfers belong to the upload manager and outlive the page.
abstract interface class UploadsControls implements Listenable {
  /// What the page shows; null until the local uploads have loaded.
  UploadsOverview? get overview;

  /// How many rows the list has; null until the count is known.
  int? get rowCount;

  /// A local read of the list failed: the page says so in place of the rows.
  bool get rowsFailed;

  /// The row at [index] (from 0), or null while its page is not loaded: the
  /// page shows a placeholder, never another row.
  UploadRow? rowAt(int index);

  /// The row at [index] came on screen, or left it: the controller listens
  /// only to the pages on screen.
  void rowShown(int index);
  void rowHidden(int index);

  /// Each run with its line; empty until the local uploads have loaded.
  List<UploadRunLine> get runs;

  /// The bytes [itemUuid]'s transfer has sent, null while unknown; a chunk
  /// notifies only this item's listeners.
  ValueListenable<int?> progressOf(String itemUuid);

  /// The last Add files / reselect message, until dismissed.
  UploadsNotice? get notice;

  /// Add files is picking or hashing.
  bool get adding;

  /// The storage usage line; null while the figures are unknown.
  String? get usageText;

  /// How many files wait to be checked, and that checking is slower while
  /// the server is busy; each null when it does not apply.
  String? get waitingToCheckLine;
  String? get serverBusyLine;

  /// The batches of no run of this device, each with its own line.
  List<UploadBatchLine> get otherBatches;

  /// The Import without review setting of this device (off while it loads).
  bool get importWithoutReview;
  Future<void> setImportWithoutReview(bool value);

  /// Sends the failed automatic imports of a run or of a batch again.
  Future<void> retryFailedImports({String? runId, String? batchUuid});

  /// Whether this run's or this batch's failed imports are being sent again
  /// (exactly one argument).
  bool retryingImports({String? runId, String? batchUuid});

  /// The page is on screen and the app in the foreground (drives the
  /// manager's status polling).
  void setPageVisible(bool visible);

  /// Opens the file picker and adds the picked files.
  Future<void> addFiles();

  /// Add folder is offered on this device (desktop builds only).
  bool get offersAddFolder;

  /// The folder being read for audio files and how many were found so far;
  /// null when no folder is being read.
  ({String folderName, int? audioFound})? get folderWalk;

  /// Ends the folder read; what it found is dropped, no sheet is shown.
  void stopFolderWalk();

  /// Picks a folder, walks it, asks [confirm] (the page's sheet: true on
  /// Upload, false on Cancel or dismissal) and on true uploads the folder as
  /// one run.
  Future<void> addFolder({
    required Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
  });

  /// "Choose folder" on a run waiting for its folder: picks a folder; the
  /// run's own continues the run, another goes on as [addFolder] does, with
  /// `notThisUploadsFolder` true so the sheet says it starts a new upload.
  Future<void> chooseFolderAgain(
    String runId, {
    required Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
  });

  Future<void> cancel(String itemUuid);

  /// Cancels a run that is preparing, sending or waiting for its folder: its
  /// files not prepared yet and those whose bytes the server has not
  /// received; files that finished uploading are kept.
  Future<void> cancelRun(String runId);

  /// The Cancel box opened: the upload's server state is read again now.
  void refreshForCancelBox();

  /// "Reselect file to retry": picks the file again for [itemUuid].
  Future<void> reselect(String itemUuid);

  /// Retries a failed item (the server re-checks it or takes its bytes again).
  Future<void> retry(String itemUuid);

  void dismissNotice();

  /// Null until [loadChildren] was called for [parentItemUuid].
  ChildListState? childrenOf(String parentItemUuid);

  /// [quiet]: a list already shown stays on screen while it is read again
  /// and when that read fails.
  Future<void> loadChildren(
    String batchUuid,
    String parentItemUuid, {
    bool quiet = false,
  });

  /// Another server page of [parentItemUuid]'s files is there to read.
  bool childrenHaveMore(String parentItemUuid);

  /// Reads the next server page of [parentItemUuid]'s files (the list nears
  /// its end); a failure leaves the list as it is and sets
  /// [childrenLoadFailed]. While that is set only [retry] (the page's Try
  /// again) reads again.
  Future<void> loadMoreChildren(String parentItemUuid, {bool retry = false});

  /// The last read of [parentItemUuid]'s next server page failed.
  bool childrenLoadFailed(String parentItemUuid);

  /// [parentItemUuid]'s files are no longer shown: they are not read again.
  void closeChildren(String parentItemUuid);

  void dispose();
}

typedef UploadsControlsFactory = UploadsControls Function();

/// Creates the Uploads page's controller. Override in tests.
final uploadsControllerFactoryProvider = Provider<UploadsControlsFactory>(
  (ref) =>
      () => UploadsController(ref),
);

class UploadsController extends ChangeNotifier implements UploadsControls {
  UploadsController(this._ref) {
    _overviewSub = _ref.listen<UploadsOverview?>(uploadsOverviewProvider, (
      _,
      next,
    ) {
      _overview = next;
      _notify();
    }, fireImmediately: true);
    _usageSub = _ref.listen<UploadUsage?>(uploadUsageProvider, (_, next) {
      _usageText = usageLineText(next);
      _waitingToCheckLine = waitingToCheckText(next);
      _serverBusyLine = serverBusyText(next);
      _notify();
    }, fireImmediately: true);
    _settingsSub = _ref.listen<AsyncValue<AppSettings>>(settingsProvider, (
      _,
      next,
    ) {
      _importWithoutReview = next.get(Setting.importWithoutReview);
      _notify();
    }, fireImmediately: true);
  }

  final Ref _ref;
  late final ProviderSubscription<UploadsOverview?> _overviewSub;
  late final ProviderSubscription<UploadUsage?> _usageSub;
  late final ProviderSubscription<AsyncValue<AppSettings>> _settingsSub;
  String? _usageText;
  String? _waitingToCheckLine;
  String? _serverBusyLine;
  bool _importWithoutReview = false;

  /// 'run:ID' or 'batch:UUID' of each Try again being sent.
  final Set<String> _retryingImports = {};
  UploadsOverview? _overview;
  UploadsNotice? _notice;
  bool _adding = false;
  ({String folderName, int? audioFound})? _folderWalk;

  /// The number of the folder read on screen; Stop moves it on, so a read
  /// whose number is no longer current ends unseen.
  int _walkGeneration = 0;

  /// The `runStored` of the add whose folder read is on screen.
  void Function()? _releaseWalk;
  bool _reselecting = false;

  /// The items whose Retry is in flight (one at a time per item).
  final _retrying = <String>{};
  bool _disposed = false;
  final _children = <String, ChildListState>{};
  final _childLoads = <String, int>{};
  // The archive whose files the shared reader has open.
  String? _openChildren;
  final _loadingMore = <String>{};
  // The archives whose next page failed: read again only on Try again.
  final _moreFailed = <String>{};

  // The list's rows: the count, and the pages on screen with their listeners.
  bool _rowsStarted = false;
  int? _rowCount;
  bool _countFailed = false;
  final _failedPages = <int>{};
  StreamSubscription<int>? _countSub;
  final _pages = <int, List<UploadIntentRecord>>{};
  final _pageSubs = <int, StreamSubscription<List<UploadIntentRecord>>>{};
  // Page number to how many of its rows are on screen.
  final _shown = <int, int>{};

  void _fail(Object error) {
    // The type only: never the message, which can carry paths.
    debugPrint('Uploads action failed: ${error.runtimeType}');
    _notice = switch (error) {
      // The page already says why network actions are off; the notice says
      // the same.
      UploadsUnavailable() => UploadsNotice(
        _overview?.unavailableText ?? "Uploads aren't available right now",
      ),
      UploadIntentMissing() => const UploadsNotice(reviewItemNotHereText),
      _ => UploadsNotice(reviewActionFailedText(error)),
    };
  }

  @override
  UploadsOverview? get overview => _overview;

  @override
  String? get usageText => _usageText;

  @override
  String? get waitingToCheckLine => _waitingToCheckLine;

  @override
  String? get serverBusyLine => _serverBusyLine;

  @override
  bool get importWithoutReview => _importWithoutReview;

  @override
  List<UploadBatchLine> get otherBatches => [
    for (final b in _overview?.otherBatches ?? const <UploadBatchSummary>[])
      UploadBatchLine(
        batchUuid: b.batchUuid,
        title: b.title,
        tally: b.tallyLine,
        importFailed: b.importFailed,
        reviewBatchUuid: b.reviewBatchUuid,
      ),
  ];

  @override
  List<UploadRunLine> get runs {
    final overview = _overview;
    if (overview == null) return const [];
    final connected = overview.serverActionsEnabled;
    return [
      for (final run in overview.runs)
        UploadRunLine(
          runId: run.runId,
          label: run.label,
          line:
              runLine(
                run,
                connected: connected,
                serverOffersUploads:
                    overview.availability != UploadsAvailability.notAdvertised,
              ) ??
              run.notAddedLine,
          offersFolderPick: run.offersFolderPick,
          offersCancel: run.offersCancel,
          tally: run.tallyLine,
          importFailed: run.importFailed,
          reviewBatchUuid: run.reviewBatchUuid,
          reviewBatchUuids: run.reviewBatchUuids,
          cancelCount: run.cancelCount,
          keptCount: run.keptCount,
          nothingLeftToCancel: run.nothingLeftToCancel,
        ),
    ];
  }

  @override
  ValueListenable<int?> progressOf(String itemUuid) =>
      _ref.read(uploadManagerProvider).progressOf(itemUuid);

  @override
  UploadsNotice? get notice => _notice;
  @override
  bool get adding => _adding;
  @override
  ({String folderName, int? audioFound})? get folderWalk => _folderWalk;

  @override
  void stopFolderWalk() {
    if (_folderWalk == null) return;
    _walkGeneration++;
    _folderWalk = null;
    final release = _releaseWalk;
    _releaseWalk = null;
    release?.call();
    _notify();
  }

  @override
  bool get rowsFailed => _countFailed || _failedPages.isNotEmpty;

  @override
  int? get rowCount {
    if (!_rowsStarted && !_disposed) {
      _rowsStarted = true;
      _countSub = _ref
          .read(uploadsListReadsProvider)
          .watchRowCount()
          .listen(
            (count) {
              _rowCount = count;
              _countFailed = false;
              _notify();
            },
            onError: (Object error) {
              _logRowsReadFailed(error);
              _countFailed = true;
              _notify();
            },
          );
    }
    return _rowCount;
  }

  @override
  UploadRow? rowAt(int index) {
    final overview = _overview;
    final page = _pages[index ~/ uploadsListPageSize];
    final at = index % uploadsListPageSize;
    if (overview == null || page == null || at >= page.length) return null;
    return overview.rowFor(page[at]);
  }

  @override
  void rowShown(int index) {
    final page = index ~/ uploadsListPageSize;
    _shown[page] = (_shown[page] ?? 0) + 1;
    _syncPages();
  }

  @override
  void rowHidden(int index) {
    final page = index ~/ uploadsListPageSize;
    final left = (_shown[page] ?? 1) - 1;
    if (left <= 0) {
      _shown.remove(page);
    } else {
      _shown[page] = left;
    }
    _syncPages();
  }

  /// Listens to the pages with a row on screen and to no other, except a page
  /// whose read failed: the failure takes its rows off the screen, so it keeps
  /// its listener until its next value clears the failure.
  void _syncPages() {
    if (_disposed) return;
    for (final page in _shown.keys) {
      if (_pageSubs.containsKey(page)) continue;
      _pageSubs[page] = _ref
          .read(uploadsListReadsProvider)
          .watchPage(
            offset: page * uploadsListPageSize,
            limit: uploadsListPageSize,
          )
          .listen(
            (rows) {
              _pages[page] = rows;
              _failedPages.remove(page);
              _notify();
            },
            onError: (Object error) {
              _logRowsReadFailed(error);
              _failedPages.add(page);
              _notify();
            },
          );
    }
    for (final page in [..._pageSubs.keys]) {
      if (_shown.containsKey(page) || _failedPages.contains(page)) continue;
      unawaited(_pageSubs.remove(page)!.cancel());
      _pages.remove(page);
    }
  }

  /// A local read of the list failed: only the error's type is logged.
  void _logRowsReadFailed(Object error) {
    developer.log('${error.runtimeType}', name: 'UploadsController');
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void setPageVisible(bool visible) {
    _ref.read(uploadsVisibilityProvider).setVisible(visible);
    if (visible) unawaited(_ref.read(uploadUsageProvider.notifier).refresh());
  }

  @override
  Future<void> addFiles() async {
    if (_adding || _overview?.canAddFiles != true) return;
    await _whileAdding((runStored) async {
      final selection = await _ref.read(uploadSourcePickerProvider).pick();
      if (selection.isEmpty) return;
      final unreadable = leftOutReasonText(LeftOutReason.unreadable);
      final lines = [
        for (final name in selection.unavailable) '$name: $unreadable',
      ];
      if (selection.sources.isNotEmpty) {
        final result = await _ref
            .read(uploadManagerProvider)
            .addFiles(selection.sources, onRunStored: runStored);
        for (final f in result.leftOut) {
          lines.add('${f.displayName}: ${leftOutReasonText(f.reason)}');
        }
      }
      if (lines.isNotEmpty && !_disposed) {
        final total = lines.length;
        _notice = UploadsNotice(
          total == 1
              ? '1 file was left out'
              : '${formatCount(total)} files were left out',
          [
            ...lines.take(_noticeLines),
            if (total > _noticeLines) moreLeftOutText(total - _noticeLines),
          ],
        );
      }
    });
  }

  /// Holds [adding] while [add] runs, until [add] calls the `runStored` it is
  /// given (its run exists: Add files, Add folder and "Choose folder" are free
  /// again while the run is prepared), Stop ends its folder read, or it ends;
  /// a failure becomes the notice.
  Future<void> _whileAdding(
    Future<void> Function(void Function() runStored) add,
  ) async {
    _adding = true;
    _notify();
    var stored = false;
    try {
      await add(() {
        if (stored) return;
        stored = true;
        _adding = false;
        _notify();
      });
    } catch (e) {
      _fail(e);
    } finally {
      // Once the run was stored, [adding] may already belong to a later add.
      if (!stored) _adding = false;
      _notify();
    }
  }

  @override
  bool get offersAddFolder => switch (defaultTargetPlatform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };

  /// How many left-out files a notice lists by name.
  static const _noticeLines = 20;

  @override
  Future<void> addFolder({
    required Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
  }) async {
    if (_adding || _overview?.canAddFiles != true) return;
    await _whileAdding((runStored) async {
      final path = await _ref.read(uploadSourcePickerProvider).pickFolder();
      if (path == null || _disposed) return;
      // The folder of a run waiting for it continues that run.
      for (final run in runs) {
        if (!run.offersFolderPick) continue;
        if (await _continueRun(run.runId, path, runStored)) return;
        if (_disposed) return;
      }
      await _addPickedFolder(path, confirm, runStored);
    });
  }

  @override
  Future<void> chooseFolderAgain(
    String runId, {
    required Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
  }) async {
    if (_adding) return;
    await _whileAdding((runStored) async {
      final path = await _ref.read(uploadSourcePickerProvider).pickFolder();
      if (path == null || _disposed) return;
      if (await _continueRun(runId, path, runStored) || _disposed) return;
      // A run cancelled while its folder was walked starts nothing new.
      if (!runs.any((r) => r.runId == runId && r.offersFolderPick)) return;
      // Another folder is a new run, which needs what Add folder needs.
      if (_overview?.canAddFiles != true) throw const UploadsUnavailable();
      await _addPickedFolder(
        path,
        confirm,
        runStored,
        notThisUploadsFolder: true,
      );
    });
  }

  /// Offers [path] to the run [runId] waiting for its folder; true when it
  /// continues. A folder that cannot be read is said, and ends the pick. Its
  /// read is shown as Add folder's is; a read the person stopped also ends
  /// the pick, and touches nothing.
  Future<bool> _continueRun(
    String runId,
    String path,
    void Function() runStored,
  ) async {
    final name = p.basename(path);
    final walk = ++_walkGeneration;
    bool current() => _walkGeneration == walk;
    _folderWalk = (folderName: name, audioFound: null);
    _releaseWalk = runStored;
    _notify();
    try {
      final continued = await _ref
          .read(uploadManagerProvider)
          .continueFolderRun(
            runId,
            path,
            // Only Stop ends it: leaving the page lets the upload continue.
            stopped: () => !current(),
            onProgress: (found) {
              if (!current()) return;
              _folderWalk = (folderName: name, audioFound: found);
              _notify();
            },
          );
      return continued || !current();
    } on UploadSourceUnavailable {
      if (!_disposed && current()) {
        _notice = UploadsNotice(folderUnreadableText(name));
      }
      return true;
    } catch (_) {
      // A read the person stopped reports nothing: a later one may be shown.
      if (!current()) return true;
      rethrow;
    } finally {
      if (current()) {
        _folderWalk = null;
        _releaseWalk = null;
        _notify();
      }
    }
  }

  /// Walks the picked folder, asks [confirm] and uploads it as a new run.
  Future<void> _addPickedFolder(
    String path,
    Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
    void Function() runStored, {
    bool notThisUploadsFolder = false,
  }) async {
    final name = p.basename(path);
    final manager = _ref.read(uploadManagerProvider);
    final FolderWalkResult walk;
    final read = ++_walkGeneration;
    bool current() => _walkGeneration == read;
    _releaseWalk = runStored;
    _folderWalk = (folderName: name, audioFound: null);
    _notify();
    try {
      walk = await manager.walkFolder(
        path,
        stopped: () => _disposed || !current(),
        onProgress: (found) {
          if (!current()) return;
          _folderWalk = (folderName: name, audioFound: found);
          _notify();
        },
      );
    } on UploadSourceUnavailable {
      if (!_disposed && current()) {
        _notice = UploadsNotice(folderUnreadableText(name));
      }
      return;
    } catch (_) {
      // A read the person stopped reports nothing: a later one may be shown.
      if (!current()) return;
      rethrow;
    } finally {
      // A read the person stopped touches nothing: a later one may be shown.
      if (current()) {
        _folderWalk = null;
        _releaseWalk = null;
        _notify();
      }
    }
    // A walk the person stopped shows no sheet and no notice.
    if (_disposed || !current()) return;
    if (walk.audioFiles.isEmpty) {
      _notice = UploadsNotice(
        noAudioFilesText(name, archives: walk.archivesSkipped),
      );
      return;
    }
    final upload = await confirm(walk, name, notThisUploadsFolder);
    if (!upload || _disposed) return;
    final result = await manager.addFolder(
      path,
      walk,
      autoImport: _importWithoutReview,
      onRunStored: runStored,
    );
    final lines = [
      for (final f in result.leftOut)
        '${f.displayName}: ${leftOutReasonText(f.reason)}',
    ];
    if (lines.isNotEmpty && !_disposed) {
      final total = lines.length;
      _notice = UploadsNotice(
        total == 1
            ? '1 file was left out'
            : '${formatCount(total)} files were left out',
        [
          ...lines.take(_noticeLines),
          if (total > _noticeLines) moreLeftOutText(total - _noticeLines),
        ],
      );
    }
  }

  @override
  Future<void> cancel(String itemUuid) async {
    try {
      await _ref.read(uploadManagerProvider).cancel(itemUuid);
    } catch (e) {
      _fail(e);
      _notify();
    }
  }

  @override
  Future<void> cancelRun(String runId) async {
    try {
      await _ref.read(uploadManagerProvider).cancelRun(runId);
    } catch (e) {
      _fail(e);
      _notify();
    }
  }

  @override
  void refreshForCancelBox() => _ref.read(uploadManagerProvider).pollNow();

  @override
  Future<void> reselect(String itemUuid) async {
    if (_reselecting) return;
    _reselecting = true;
    try {
      final selection = await _ref.read(uploadSourcePickerProvider).pickOne();
      if (_disposed || selection.isEmpty) return;
      final String? message;
      if (selection.sources.isEmpty) {
        message = reselectOutcomeText(ReselectOutcome.unreadable);
      } else {
        final outcome = await _ref
            .read(uploadManagerProvider)
            .reselect(itemUuid, selection.sources.first);
        message = reselectOutcomeText(outcome);
      }
      if (message == null) return;
      _notice = UploadsNotice(message);
      _notify();
    } catch (e) {
      _fail(e);
      _notify();
    } finally {
      _reselecting = false;
    }
  }

  @override
  Future<void> retry(String itemUuid) async {
    if (!_retrying.add(itemUuid)) return;
    try {
      final outcome = await _ref.read(uploadManagerProvider).retry(itemUuid);
      final message = retryOutcomeText(outcome);
      if (message != null) _notice = UploadsNotice(message);
    } catch (e) {
      _fail(e);
    } finally {
      _retrying.remove(itemUuid);
      _notify();
    }
  }

  @override
  Future<void> setImportWithoutReview(bool value) async {
    try {
      final settings = _ref.read(settingsProvider.notifier);
      await settings.set(Setting.importWithoutReview, value);
    } catch (e) {
      _fail(e);
      _notify();
    }
  }

  static String _retryKey(String? runId, String? batchUuid) =>
      runId != null ? 'run:$runId' : 'batch:$batchUuid';

  @override
  bool retryingImports({String? runId, String? batchUuid}) =>
      _retryingImports.contains(_retryKey(runId, batchUuid));

  @override
  Future<void> retryFailedImports({String? runId, String? batchUuid}) async {
    final key = _retryKey(runId, batchUuid);
    if (!_retryingImports.add(key)) return;
    _notify();
    try {
      final r = await _ref
          .read(uploadManagerProvider)
          .retryFailedImports(runId: runId, batchUuid: batchUuid);
      _notice = UploadsNotice(retryFailedImportsText(r.sent, kept: r.kept));
    } catch (e) {
      _fail(e);
    } finally {
      _retryingImports.remove(key);
      _notify();
    }
  }

  @override
  void dismissNotice() {
    if (_notice == null) return;
    _notice = null;
    _notify();
  }

  @override
  ChildListState? childrenOf(String parentItemUuid) =>
      _children[parentItemUuid];

  @override
  Future<void> loadChildren(
    String batchUuid,
    String parentItemUuid, {
    bool quiet = false,
  }) async {
    final generation = (_childLoads[parentItemUuid] ?? 0) + 1;
    _childLoads[parentItemUuid] = generation;
    final shown = _children[parentItemUuid];
    final keep = quiet && shown is ChildListLoaded;
    if (!keep) {
      _children[parentItemUuid] = const ChildListLoading();
      _notify();
    }
    void onRefreshed(ZipChildren snapshot) {
      // A newer read of this archive, or another archive, owns it.
      if (_disposed ||
          _childLoads[parentItemUuid] != generation ||
          _openChildren != parentItemUuid) {
        return;
      }
      _children[parentItemUuid] = ChildListLoaded(snapshot);
      _notify();
    }

    final reader = _ref.read(uploadZipChildrenProvider);
    ChildListState result;
    try {
      // A list on screen is read again as far as it was paged.
      result = ChildListLoaded(
        await (keep
            ? reader.refresh(
                batchUuid,
                parentItemUuid,
                onRefreshed: onRefreshed,
              )
            : reader.open(batchUuid, parentItemUuid, onRefreshed: onRefreshed)),
      );
      _openChildren = parentItemUuid;
      _moreFailed.remove(parentItemUuid);
    } catch (e) {
      // A list the server no longer keeps is gone, also on a quiet reload.
      result = isBatchForgotten(e)
          ? const ChildListGone()
          : (keep ? shown : const ChildListFailed());
    }
    // A newer request for this archive owns the answer.
    if (_disposed || _childLoads[parentItemUuid] != generation) return;
    _children[parentItemUuid] = result;
    _notify();
  }

  @override
  bool childrenHaveMore(String parentItemUuid) =>
      _openChildren == parentItemUuid &&
      _children[parentItemUuid] is ChildListLoaded &&
      _ref.read(uploadZipChildrenProvider).hasMore;

  @override
  bool childrenLoadFailed(String parentItemUuid) =>
      _moreFailed.contains(parentItemUuid);

  @override
  Future<void> loadMoreChildren(
    String parentItemUuid, {
    bool retry = false,
  }) async {
    if (_disposed || !childrenHaveMore(parentItemUuid)) return;
    // After a failure only Try again asks again, not every build.
    if (!retry && _moreFailed.contains(parentItemUuid)) return;
    // One read at a time per archive: every build near the end asks.
    if (!_loadingMore.add(parentItemUuid)) return;
    final generation = _childLoads[parentItemUuid];
    final reader = _ref.read(uploadZipChildrenProvider);
    if (_moreFailed.remove(parentItemUuid)) _notify();
    try {
      await reader.loadMore();
    } catch (e) {
      // The type only: never the message. The list stays as it is and the
      // page says the next files could not be read.
      debugPrint('Uploads files page failed: ${e.runtimeType}');
      if (!_disposed &&
          _childLoads[parentItemUuid] == generation &&
          _openChildren == parentItemUuid) {
        if (isBatchForgotten(e)) {
          // The server no longer keeps the archive: reading on cannot help,
          // so it reads as gone, as a first load does.
          _children[parentItemUuid] = const ChildListGone();
        } else {
          _moreFailed.add(parentItemUuid);
        }
        _notify();
      }
      return;
    } finally {
      _loadingMore.remove(parentItemUuid);
    }
    // A newer read of this archive, or another archive, owns the reader.
    if (_disposed ||
        _childLoads[parentItemUuid] != generation ||
        _openChildren != parentItemUuid) {
      return;
    }
    _children[parentItemUuid] = ChildListLoaded(reader.snapshot);
    _notify();
  }

  @override
  void closeChildren(String parentItemUuid) {
    if (_disposed) return;
    _ref.read(uploadZipChildrenProvider).close(parentItemUuid);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _ref.read(uploadsVisibilityProvider).setVisible(false);
    final open = _openChildren;
    if (open != null) _ref.read(uploadZipChildrenProvider).close(open);
    _disposed = true;
    unawaited(_countSub?.cancel());
    for (final sub in _pageSubs.values) {
      unawaited(sub.cancel());
    }
    _pageSubs.clear();
    _pages.clear();
    _overviewSub.close();
    _usageSub.close();
    _settingsSub.close();
    super.dispose();
  }
}
