import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:frontend/api/gated_send.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/features/manage_library/viewmodel/deletions_reading.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:riverpod/riverpod.dart';

/// Why a page of the server's list, the one that follows [after], could not be
/// read. [refusal] is known only of a server that was not asked.
typedef ReceiptsFailure = ({
  String? after,
  bool needsConnection,
  BindingRefusal? refusal,
});

/// The server's list of deletions, read page by page, one request at a time.
/// The deletions it calls unfinished are handed to the job manager.
class ReceiptPages {
  ReceiptPages._(
    this._api,
    this._manager, {
    required bool Function() isOffline,
    required VoidCallback onChange,
  }) : _isOffline = isOffline,
       _onChange = onChange;

  final LibraryToolsApi _api;
  final DeleteJobsManager _manager;
  final bool Function() _isOffline;

  /// Called when an answer or the connection changed something, and not for
  /// what a call of this class changes at once.
  final VoidCallback _onChange;
  final _closed = Completer<void>();

  /// In the server's order, the newest first.
  List<DeletionJobSummaryDto> _listed = const [];
  String? _next;
  ReceiptsFailure? _failure;
  bool _isReading = false;

  /// Whether the first page is to be read once the page being read is there.
  bool _owesFirst = false;
  bool _isUnfinishedLoaded = false;
  bool _isLoadingUnfinished = false;

  /// The deletions the server calls finished.
  Iterable<DeletionJobSummaryDto> get receipts => _listed.where(_isFinished);

  bool get isReading => _isReading;
  bool get isLoadingUnfinished => _isLoadingUnfinished;
  bool get hasMore => _next != null;
  ReceiptsFailure? get failure => _failure;

  /// Whether the server lists an unfinished deletion that the job manager does
  /// not have.
  bool get lacksUnfinished => _listed.any(_isLacking);

  bool _isLacking(DeletionJobSummaryDto job) =>
      !_isFinished(job) && !_manager.jobs.value.containsKey(job.operationUuid);

  static bool _isFinished(DeletionJobSummaryDto job) =>
      DeleteJobPhase.fromStatus(job.status).isTerminal;

  /// Reads the first page, after the one that is being read. The rows stay.
  void readFirst() {
    if (_isReading) {
      _owesFirst = true;
    } else {
      unawaited(_read(null));
    }
  }

  void readMore() {
    if (_isReading || _failure != null || _next == null) return;
    unawaited(_read(_next));
  }

  /// Reads the page that failed.
  void readAgain() {
    if (!_isReading) unawaited(_read(_failure?.after));
  }

  /// Asks again for every unfinished deletion with the next first page.
  void forgetUnfinished() => _isUnfinishedLoaded = false;

  Future<void> _read(String? after) async {
    _failure = null;
    if (_isOffline()) {
      _failure = (after: after, needsConnection: true, refusal: null);
      return;
    }
    _isReading = true;
    if (after == null && !_isUnfinishedLoaded) unawaited(_loadUnfinished());
    try {
      final page = await _api.listJobs(
        after: after,
        abortTrigger: _closed.future,
        waitForBinding: false,
      );
      if (_closed.isCompleted) return;
      after == null ? _putFirst(page) : _putNext(page);
      if (lacksUnfinished) unawaited(_loadUnfinished());
    } on Object catch (error) {
      if (_closed.isCompleted) return;
      _failure = _failureOf(error, after);
    }
    _isReading = false;
    if (_owesFirst) {
      _owesFirst = false;
      unawaited(_read(null));
    }
    _onChange();
  }

  /// The rows after the last one of [page] stay, unless it was not among the
  /// rows: others may then stand between.
  void _putFirst(DeletionJobPageDto page) {
    final last = page.jobs.lastOrNull?.operationUuid;
    final place = _listed.indexWhere((job) => job.operationUuid == last);
    final keepsRest = page.nextAfter != null && place >= 0;
    _listed = [...page.jobs, if (keepsRest) ..._listed.skip(place + 1)];
    // Without rows after it, the page's own end counts.
    if (_listed.length == page.jobs.length) _next = page.nextAfter;
  }

  void _putNext(DeletionJobPageDto page) {
    final known = {for (final job in _listed) job.operationUuid};
    _listed = [
      ..._listed,
      ...page.jobs.where((job) => !known.contains(job.operationUuid)),
    ];
    _next = page.nextAfter;
  }

  ReceiptsFailure _failureOf(Object error, String? after) {
    if (error is BindingNotVerified) {
      _whenVerified.arm();
      return (after: after, needsConnection: true, refusal: error.reason);
    }
    // Only the type: an error's text can carry an address.
    developer.log('${error.runtimeType}', name: 'DeletionReceipts');
    return (
      after: after,
      needsConnection: isForWantOfConnection(error),
      refusal: null,
    );
  }

  late final _whenVerified = ReloadWhenVerified(
    whenVerified: _api.whenVerified,
    onVerified: _connectionIsBack,
  );

  void _connectionIsBack() {
    if (_closed.isCompleted) return;
    if (_failure?.needsConnection != true && _isUnfinishedLoaded) return;
    readAgain();
    _onChange();
  }

  Future<void> _loadUnfinished() async {
    if (_isLoadingUnfinished) return;
    _isLoadingUnfinished = true;
    final isLoaded = await _manager.loadUnfinished();
    if (isLoaded) await _readEnded();
    if (_closed.isCompleted) return;
    _isLoadingUnfinished = false;
    _isUnfinishedLoaded = isLoaded;
    _onChange();
  }

  /// Reads each deletion that a page has as unfinished and the server's list of
  /// those no longer has: it has ended since.
  Future<void> _readEnded() async {
    for (final id in [
      for (final job in _listed.where(_isLacking)) job.operationUuid,
    ]) {
      if (_closed.isCompleted) return;
      try {
        final job = await _api.getJob(id, abortTrigger: _closed.future);
        final ended = DeletionJobSummaryDto(
          operationUuid: id,
          createdAt: job.createdAt,
          status: job.status,
          itemCount: job.itemCount,
          stateCounts: const {},
        );
        _listed = [
          for (final listed in _listed)
            listed.operationUuid == id ? ended : listed,
        ];
      } on Object catch (error) {
        developer.log('${error.runtimeType}', name: 'DeletionReceipts');
      }
    }
  }
}

/// The receipts of the Deletions page. It tells its listeners of every change,
/// though it stays the same object.
final receiptPagesProvider = Provider.autoDispose<ReceiptPages>((ref) {
  final pages = ReceiptPages._(
    ref.watch(libraryToolsApiProvider),
    ref.watch(deleteJobsManagerProvider),
    isOffline: () => ref.read(offlineModeProvider),
    onChange: ref.notifyListeners,
  );
  ref
    ..listen(offlineModeProvider, (_, isOffline) {
      if (!isOffline) pages._connectionIsBack();
    })
    ..onDispose(pages._closed.complete);
  return pages;
});
