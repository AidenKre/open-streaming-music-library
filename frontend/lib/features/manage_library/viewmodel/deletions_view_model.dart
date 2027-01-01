import 'dart:async';

import 'package:collection/collection.dart';
import 'package:frontend/features/manage_library/viewmodel/build_deletions_state.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_commands.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_reading.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_state.dart';
import 'package:frontend/features/manage_library/viewmodel/receipt_pages.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:riverpod/riverpod.dart';

/// The deletions of the signed-in user: those under way and the receipts.
class DeletionsViewModel extends ViewModel<DeletionsState>
    implements DeletionsCommands {
  late DeletionsReading _reading;
  late ReceiptPages _pages;
  late DeletedTracks _tracks;
  late Map<String, AsyncValue<DeleteJob>> _readings;
  bool _isStarted = false;

  final _opened = <String>{};

  /// The open rows that were opened as receipts.
  final _openedReceipts = <String>{};

  /// The deletions that are receipts, also those below the pages loaded.
  final _receiptIds = <String>{};

  /// The finished deletions that a first page was asked for.
  final _awaited = <String>{};

  DeleteJobsManager get _manager => ref.read(deleteJobsManagerProvider);

  @override
  DeletionsState build() {
    keepWhileOpen(ref, const OpenDeletionJobs());
    listenForArrivals(ref, const OpenDeletionJobs(), _onArrival);
    _reading = ref.watch(deletionsReadingProvider);
    _pages = ref.watch(receiptPagesProvider);
    _tracks = ref.watch(deletedTracksProvider);
    _readings = _watchReadings();
    if (!_isStarted) {
      _isStarted = true;
      _awaited.addAll([
        for (final job in _reading.jobs.values)
          if (job.phase.hasReceipt) job.operationUuid,
      ]);
      // Dismissed, or opened from the history, on an earlier visit.
      _receiptIds.addAll(_awaited.where(_reading.acknowledged.contains));
      _pages.readFirst();
    }
    _acknowledgeRead();
    return _currentState();
  }

  /// The readings of the opened receipts, the same as for the names in their
  /// rows. Offline, none is started.
  Map<String, AsyncValue<DeleteJob>> _watchReadings() => {
    for (final id in _openedReceipts)
      if (!_reading.isOffline || ref.exists(receiptJobProvider(id)))
        id: ref.watch(receiptJobProvider(id)),
  };

  /// Opening a deletion that this device does not hold counts as having seen
  /// how it ended, once it was read.
  void _acknowledgeRead() {
    final manager = _manager;
    for (final MapEntry(key: id, value: asked) in _readings.entries) {
      if (!asked.hasValue ||
          _reading.jobs.containsKey(id) ||
          _reading.acknowledged.contains(id)) {
        continue;
      }
      // No other provider may change while this one builds.
      scheduleMicrotask(() => manager.acknowledge(id));
    }
  }

  void _onArrival() {
    _pages
      ..forgetUnfinished()
      ..readFirst();
    ref.invalidateSelf();
  }

  void _show() => state = _currentState();

  DeletionsState _currentState() {
    _receiptIds.addAll(_pages.receipts.map((job) => job.operationUuid));
    final notInReceipts = [
      for (final job in _reading.jobs.values)
        if (!_receiptIds.contains(job.operationUuid)) job,
    ];
    _awaitReceiptsOf(notInReceipts);
    _lookUpTracksOf([
      ...notInReceipts,
      ..._opened
          .map((id) => _readings[id]?.value ?? _reading.jobs[id])
          .nonNulls,
    ]);
    return DeletionsParts(
      reading: _reading,
      notInReceipts: notInReceipts,
      pages: _pages,
      tracks: _tracks,
      opened: _opened,
      readings: _readings,
    ).build();
  }

  void _awaitReceiptsOf(List<DeleteJob> jobs) {
    final ended = [
      for (final job in jobs)
        if (job.phase.hasReceipt) job.operationUuid,
    ];
    if (ended.where(_awaited.add).toList().isNotEmpty) _pages.readFirst();
  }

  /// Looks up the tracks that the server gave no name for.
  void _lookUpTracksOf(List<DeleteJob> shown) {
    unawaited(
      _tracks.lookUp([
        for (final job in shown)
          if (job.items.isEmpty)
            for (final target in job.targets) target.uuidId
          else
            for (final item in job.items)
              if (item.serverTitle?.trim().isEmpty ?? true) item.uuid,
      ]),
    );
  }

  DeletionRow? _rowOf(String id) => [
    ...state.notInReceipts,
    ...state.receipts,
  ].firstWhereOrNull((row) => row.id == id);

  @override
  void openNotInReceipts(String id) {
    _opened.add(id);
    _show();
  }

  @override
  void openReceipt(String id) {
    _opened.add(id);
    _openedReceipts.add(id);
    ref.invalidateSelf();
  }

  @override
  void pressDetailsTryAgain(String id) {
    if (_rowOf(id)?.details?.status case ErrorStatus(canRetry: true)) {
      ref
        ..invalidate(receiptJobProvider(id))
        ..invalidateSelf();
    }
  }

  @override
  void closeDetails(String id) {
    _opened.remove(id);
    _openedReceipts.remove(id);
    ref.invalidateSelf();
  }

  @override
  void pressDismiss(String id) {
    if (_rowOf(id)?.offersDismiss ?? false) _manager.dismiss(id);
  }

  @override
  void loadMore() {
    _pages.readMore();
    _show();
  }

  @override
  void pressTryAgain() {
    final failed = state.status is ErrorStatus
        ? state.status
        : state.moreStatus;
    if (failed case ErrorStatus(canRetry: true)) {
      _pages.readAgain();
      _show();
    }
  }
}

final deletionsStateProvider =
    NotifierProvider.autoDispose<DeletionsViewModel, DeletionsState>(
      DeletionsViewModel.new,
    );

final deletionsCommandsProvider = Provider.autoDispose<DeletionsCommands>(
  (ref) => ref.watch(deletionsStateProvider.notifier),
);
