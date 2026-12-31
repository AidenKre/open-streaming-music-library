import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/models/dto/upload_dtos.dart'
    show UploadBatch, UploadUsage;
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show FolderWalkResult;
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart'
    show UploadUsageNotifier;
import 'package:frontend/ui/uploads/uploads_controller.dart';

import '../helpers/upload_manager_harness.dart' show UploadsOverviewWithRows;

/// The usage provider without the route: a refresh completes and reads
/// nothing, so the usage stays unknown.
class NoUploadUsage extends UploadUsageNotifier {
  @override
  UploadUsage? build() => null;

  @override
  Future<void> refresh() async {}
}

/// A scripted upload manager: records every input, answers what the test
/// sets, and fails fast on any member it does not script. [dispose] releases
/// the progress notifiers it handed out; call it after the scope that read
/// them is disposed.
class FakeUploadManager implements UploadManager {
  final calls = <String>[];
  final added = <List<String>>[];
  AddFilesResult addResult = const AddFilesResult(
    batchUuids: ['b'],
    leftOut: [],
  );
  Object? addError;
  Object? cancelError;
  Object? reselectError;
  ReselectOutcome reselectOutcome = ReselectOutcome.accepted;
  Completer<void>? addGate;

  /// True: an add stores its run (calls `onRunStored`) before it waits on
  /// [addGate], as the manager does before the files are hashed.
  bool storesRun = false;

  /// The run that [addFolder] stores.
  String storedRunId = 'stored';
  int retrySends = 0;
  int retryKept = 0;
  Object? retryError;
  Completer<void>? retryGate;

  /// Retry of one item: each item asked for, and the answer per item
  /// ([RetryOutcome.accepted] when the test scripts none).
  final retried = <String>[];
  final retryOutcomes = <String, RetryOutcome>{};

  /// Add folder: what the walk answers (or throws), and each call.
  FolderWalkResult walkResult = const FolderWalkResult(
    audioFiles: [],
    bytesFound: 0,
    otherFiles: 0,
  );
  Exception? walkError;
  final walked = <String>[];
  final folderAdds =
      <({String path, FolderWalkResult walk, bool autoImport})>[];
  Completer<void>? walkGate;

  /// The `stopped` and `onProgress` the last walk was given.
  bool Function()? walkStopped;
  void Function(int audioFound)? walkProgress;

  @override
  Future<FolderWalkResult> walkFolder(
    String path, {
    bool Function()? stopped,
    void Function(int audioFound)? onProgress,
  }) async {
    calls.add('walkFolder');
    walked.add(path);
    walkStopped = stopped;
    walkProgress = onProgress;
    await walkGate?.future;
    if (walkError != null) throw walkError!;
    return walkResult;
  }

  @override
  Future<AddFilesResult> addFolder(
    String rootPath,
    FolderWalkResult walk, {
    required bool autoImport,
    void Function(String runId)? onRunStored,
  }) async {
    calls.add('addFolder');
    folderAdds.add((path: rootPath, walk: walk, autoImport: autoImport));
    if (storesRun) onRunStored?.call(storedRunId);
    await addGate?.future;
    if (addError != null) {
      Error.throwWithStackTrace(addError!, StackTrace.current);
    }
    return addResult;
  }

  /// Continue a run waiting for its folder: whether it goes on, and each call.
  bool continueAnswer = false;
  final continued = <({String runId, String path})>[];

  /// Runs while the folder is offered, before the answer.
  Future<void> Function()? onContinue;

  /// The `stopped` and `onProgress` the last continue was given.
  bool Function()? continueStopped;
  void Function(int audioFound)? continueProgress;

  @override
  Future<FolderWalkResult?> continueFolderRun(
    String runId,
    String pickedPath, {
    bool Function()? stopped,
    void Function(int audioFound)? onProgress,
  }) async {
    calls.add('continueFolderRun');
    continued.add((runId: runId, path: pickedPath));
    continueStopped = stopped;
    continueProgress = onProgress;
    await onContinue?.call();
    return continueAnswer ? walkResult : null;
  }

  @override
  Future<({int sent, int kept})> retryFailedImports({
    String? runId,
    String? batchUuid,
  }) async {
    calls.add('retryFailedImports ${runId ?? batchUuid}');
    await retryGate?.future;
    if (retryError != null) {
      Error.throwWithStackTrace(retryError!, StackTrace.current);
    }
    return (sent: retrySends, kept: retryKept);
  }

  @override
  Future<RetryOutcome> retry(String itemUuid) async {
    calls.add('retry $itemUuid');
    retried.add(itemUuid);
    await retryGate?.future;
    return retryOutcomes[itemUuid] ?? RetryOutcome.accepted;
  }

  @override
  Future<AddFilesResult> addFiles(
    List<FileUploadSource> sources, {
    void Function()? onRunStored,
  }) async {
    calls.add('addFiles');
    added.add([for (final s in sources) s.displayName]);
    if (storesRun) onRunStored?.call();
    await addGate?.future;
    if (addError != null) {
      Error.throwWithStackTrace(addError!, StackTrace.current);
    }
    return addResult;
  }

  @override
  Future<void> cancel(String itemUuid) async {
    calls.add('cancel $itemUuid');
    await cancelGate?.future;
    if (cancelError != null) {
      Error.throwWithStackTrace(cancelError!, StackTrace.current);
    }
  }

  @override
  Future<void> cancelRun(String runId) async {
    calls.add('cancelRun $runId');
    await cancelGate?.future;
    if (cancelError != null) {
      Error.throwWithStackTrace(cancelError!, StackTrace.current);
    }
  }

  /// While set, [cancel] and [cancelRun] wait for it.
  Completer<void>? cancelGate;

  @override
  Future<void> dismiss(String itemUuid) async => calls.add('dismiss $itemUuid');

  /// The answers of [uploadAnyway], one per call; accepted when there is none.
  final uploadAnywayOutcomes = <ReselectOutcome>[];

  @override
  Future<ReselectOutcome> uploadAnyway(
    String itemUuid, {
    FileUploadSource? picked,
  }) async {
    calls.add(['uploadAnyway', itemUuid, ?picked?.displayName].join(' '));
    return uploadAnywayOutcomes.isEmpty
        ? ReselectOutcome.accepted
        : uploadAnywayOutcomes.removeAt(0);
  }

  @override
  void pollNow() => calls.add('pollNow');

  @override
  Future<ReselectOutcome> reselect(
    String itemUuid,
    FileUploadSource source,
  ) async {
    calls.add('reselect $itemUuid ${source.displayName}');
    if (reselectError != null) {
      Error.throwWithStackTrace(reselectError!, StackTrace.current);
    }
    return reselectOutcome;
  }

  // What the overview reads: nothing from the server, nothing on its way.
  final _batches = ValueNotifier<Map<String, UploadBatch>>(const {});
  final _none = ValueNotifier<Set<String>>(const {});

  @override
  ValueListenable<Map<String, UploadBatch>> get batches => _batches;

  @override
  ValueListenable<Set<String>> get otherDeviceSending => _none;

  @override
  ValueListenable<Set<String>> get preparationsWaitingForServer => _none;

  @override
  ValueListenable<Map<String, int>> get progress => _noProgress;
  final _noProgress = ValueNotifier<Map<String, int>>(const {});

  @override
  Future<void> quiesce() async => calls.add('quiesce');

  /// One notifier per item, the same one on every ask, until [dispose].
  final itemProgress = <String, ValueNotifier<int?>>{};

  @override
  ValueListenable<int?> progressOf(String itemUuid) =>
      itemProgress.putIfAbsent(itemUuid, () => ValueNotifier<int?>(null));

  /// Releases the progress notifiers; the fake is not used afterwards.
  void dispose() {
    for (final n in itemProgress.values) {
      n.dispose();
    }
    itemProgress.clear();
    _batches.dispose();
    _none.dispose();
    _noProgress.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add('unexpected ${invocation.memberName}');
    return super.noSuchMethod(invocation);
  }
}

/// Scriptable Uploads page controller for widget tests.
class FakeUploadsControls extends ChangeNotifier implements UploadsControls {
  FakeUploadsControls({this.overview});

  @override
  UploadsOverview? overview;
  @override
  UploadsNotice? notice;
  @override
  bool adding = false;
  @override
  String? usageText;
  @override
  String? waitingToCheckLine;
  @override
  String? serverBusyLine;
  @override
  List<UploadBatchLine> otherBatches = const [];
  @override
  bool importWithoutReview = false;
  @override
  bool offersAddFolder = false;
  @override
  ({String folderName, int? audioFound})? folderWalk;

  /// How many times the page asked for the usage figures (it does when it
  /// becomes visible).
  int usageRefreshes = 0;

  final calls = <String>[];

  /// Every visibility the page reported, in order.
  final visibility = <bool>[];
  bool disposed = false;
  final children = <String, ChildListState>{};

  void set({UploadsOverview? overview, UploadsNotice? notice, bool? adding}) {
    if (overview != null) this.overview = overview;
    this.notice = notice ?? this.notice;
    if (adding != null) this.adding = adding;
    notifyListeners();
  }

  void setChildren(String parent, ChildListState state) {
    children[parent] = state;
    notifyListeners();
  }

  /// The runs the page shows (set by the test).
  @override
  List<UploadRunLine> runs = const [];

  /// Each item's progress, and every item whose progress the page asked for.
  final _progress = <String, ValueNotifier<int?>>{};
  final progressAsked = <String>{};
  void setProgress(String itemUuid, int? bytes) =>
      _progress.putIfAbsent(itemUuid, () => ValueNotifier<int?>(null)).value =
          bytes;
  @override
  ValueListenable<int?> progressOf(String itemUuid) {
    progressAsked.add(itemUuid);
    return _progress.putIfAbsent(itemUuid, () => ValueNotifier<int?>(null));
  }

  @override
  int? get rowCount => _rows?.length;

  @override
  bool get rowsFailed => false;

  @override
  UploadRow? rowAt(int index) => _rows?[index];

  // The rows of [fakeUploadsOverview]; an overview built another way lists
  // none.
  List<UploadRow>? get _rows => switch (overview) {
    null => null,
    UploadsOverviewWithRows(:final rows) => rows,
    _ => const [],
  };

  /// Every index the page reported on screen and no longer on screen.
  final shownRows = <int>{};
  @override
  void rowShown(int index) => shownRows.add(index);
  @override
  void rowHidden(int index) => shownRows.remove(index);

  /// The archives whose list has another server page.
  final childrenMore = <String>{};
  @override
  bool childrenHaveMore(String parentItemUuid) =>
      childrenMore.contains(parentItemUuid);
  @override
  Future<void> loadMoreChildren(
    String parentItemUuid, {
    bool retry = false,
  }) async =>
      calls.add('loadMoreChildren $parentItemUuid${retry ? ' retry' : ''}');

  /// The archives whose next server page failed.
  final childrenFailed = <String>{};
  @override
  bool childrenLoadFailed(String parentItemUuid) =>
      childrenFailed.contains(parentItemUuid);

  /// The archives whose files page closed.
  final closedChildren = <String>[];
  @override
  void closeChildren(String parentItemUuid) =>
      closedChildren.add(parentItemUuid);

  @override
  void setPageVisible(bool visible) {
    visibility.add(visible);
    if (visible) usageRefreshes++;
  }

  @override
  Future<void> addFiles() async => calls.add('addFiles');

  @override
  void stopFolderWalk() => calls.add('stopFolderWalk');

  @override
  Future<void> addFolder({
    required Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
  }) async => calls.add('addFolder');

  @override
  Future<void> chooseFolderAgain(
    String runId, {
    required Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
  }) async => calls.add('chooseFolderAgain $runId');

  @override
  Future<void> cancel(String itemUuid) async => calls.add('cancel $itemUuid');

  @override
  Future<void> cancelRun(String runId) async => calls.add('cancelRun $runId');

  @override
  void refreshForCancelBox() => calls.add('refreshForCancelBox');

  @override
  Future<void> reselect(String itemUuid) async =>
      calls.add('reselect $itemUuid');

  @override
  Future<void> retry(String itemUuid) async => calls.add('retry $itemUuid');

  @override
  Future<void> setImportWithoutReview(bool value) async =>
      calls.add('setImportWithoutReview $value');

  /// The runs and batches whose Try again is in flight, as `run:ID` or
  /// `batch:UUID`.
  final retrying = <String>{};

  @override
  bool retryingImports({String? runId, String? batchUuid}) =>
      retrying.contains(runId != null ? 'run:$runId' : 'batch:$batchUuid');

  @override
  Future<void> retryFailedImports({String? runId, String? batchUuid}) async =>
      calls.add('retryFailedImports ${runId ?? batchUuid}');

  @override
  void dismissNotice() {
    calls.add('dismissNotice');
    notice = null;
    notifyListeners();
  }

  @override
  ChildListState? childrenOf(String parentItemUuid) => children[parentItemUuid];

  @override
  Future<void> loadChildren(
    String batchUuid,
    String parentItemUuid, {
    bool quiet = false,
  }) async => calls.add(
    'loadChildren $batchUuid/$parentItemUuid${quiet ? ' quiet' : ''}',
  );

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

/// A row with every field defaulted (tests override what they assert).
UploadRow fakeUploadRow(
  String uuid, {
  String name = 'song.flac',
  String batch = 'b-1',
  String status = 'Queued',
  String? detail,
  String? size = '10.0 MB',
  bool sending = false,
  int? sent,
  int? total = 10 * 1024 * 1024,
  bool attention = false,
  bool cancel = false,
  bool reselect = false,
  bool reviewTags = false,
  bool children = false,
  bool retry = false,
  bool enabled = true,
}) => UploadRow(
  itemUuid: uuid,
  batchUuid: batch,
  displayName: name,
  statusText: status,
  detailText: detail,
  sizeText: size,
  sending: sending,
  sentBytes: sent,
  totalBytes: total,
  needsAttention: attention,
  offersCancel: cancel,
  offersReselect: reselect,
  offersReviewTags: reviewTags,
  offersChildren: children,
  canCancel: cancel && enabled,
  canReselect: reselect && enabled,
  canReviewTags: reviewTags && enabled,
  canOpenChildren: children && enabled,
  offersRetry: retry,
  canRetry: retry && enabled,
  offersDismiss: false,
);

UploadsOverview fakeUploadsOverview(
  List<UploadRow> rows, {
  UploadsAvailability availability = UploadsAvailability.available,
  UploadCounts? counts,
  Set<String> otherDeviceSending = const {},
  bool transfersPaused = false,
  List<UploadRunSummary> runs = const [],
}) => UploadsOverviewWithRows(
  UploadsOverview(
    availability: availability,
    otherDeviceSending: otherDeviceSending,
    transfersPaused: transfersPaused,
    runs: runs,
    counts:
        counts ??
        UploadCounts(
          total: rows.length,
          inProgress: rows.length,
          readyForReview: 0,
          needsAttention: 0,
          done: 0,
          cancelled: 0,
          expired: 0,
        ),
  ),
  rows,
);
