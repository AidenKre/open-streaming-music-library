import 'package:flutter/foundation.dart';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/history_api.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/last_syncs.dart';

/// What the history diagnostics row shows, owned by the model.
@immutable
class HistorySyncStatus {
  const HistorySyncStatus({
    this.lastError,
    this.syncRefusal,
    this.waitingForServerSupport = false,
    this.blockedConflicts = const [],
    this.serverRegressed = false,
  });

  /// The last failure's message, cleared by a successful pass.
  final String? lastError;

  /// The server's own sentence when the last failure was a refusal it calls
  /// final; cleared with [lastError].
  final String? syncRefusal;

  /// The server doesn't advertise history sync yet (capture continues).
  final bool waitingForServerSupport;

  /// Server events whose payload differs from this device's: the pull is
  /// blocked until the user keeps the server version.
  final List<HistoryServerEvent> blockedConflicts;

  /// The server was restored from a backup older than this device's cursor.
  final bool serverRegressed;
}

/// One server-scoped history pass: upload, then pull. The body
/// of the history [SingleFlightRunner].
///
/// A 401 parks the runner without quarantining or recording anything; the
/// events stay pending until a login rebuilds the scope, or, when the 401
/// came from another server at the address, until the bound server is
/// verified again (`RecoveryTrigger.boundServerBack` reopens the runner).
///
/// Never blocks on the binding gate (it would hold a quiesce): without a
/// verified connection the pass fails with the offline wait and the next
/// connection edge requests it again. Upload failures don't stop the pull;
/// a 409 or 413/422 quarantines the affected events (retained, never
/// rewritten) and the healthy ones continue; a refusal that names no event
/// halves the batch until the refused event stands alone. A fenced write (a
/// reset) ends the pass quietly. A page or an upload response stamped by
/// another server instance is not applied: the pass reports it through
/// `onServerInstanceChanged`, sends nothing further (no next batch, no pull)
/// and fails with the offline wait. A server that was restored from an older
/// backup gets every event of this device again; when the newer database is put
/// back, it gets those that only the older one took.
class HistorySyncService {
  HistorySyncService({
    required HistoryRepository repository,
    required HistoryApi api,
    required SyncCursorStore cursors,
    required String? Function() verifiedToken,
    required bool Function() isOffline,
    required Future<bool?> Function() supportsHistory,
    Future<void> Function()? refreshCapabilities,
    void Function(ServerInstanceChangedException, int? connection)?
    onServerInstanceChanged,
    int? Function()? verifiedConnection,
    SyncRun Function()? startRun,
    ValueNotifier<HistorySyncStatus>? status,
    this.maxBatchesPerPass = 10,
    this.maxPagesPerPass = 10,
    this.pageSize = 200,
  }) : _repository = repository,
       _api = api,
       _cursors = cursors,
       _verifiedToken = verifiedToken,
       _isOffline = isOffline,
       _supportsHistory = supportsHistory,
       _refreshCapabilities = refreshCapabilities,
       _onServerInstanceChanged = onServerInstanceChanged,
       _verifiedConnection = verifiedConnection,
       _startRun = startRun,
       _status = status ?? ValueNotifier(const HistorySyncStatus());

  final HistoryRepository _repository;
  final HistoryApi _api;
  final SyncCursorStore _cursors;
  final String? Function() _verifiedToken;
  final bool Function() _isOffline;
  final Future<bool?> Function() _supportsHistory;
  final Future<void> Function()? _refreshCapabilities;
  final void Function(ServerInstanceChangedException, int? connection)?
  _onServerInstanceChanged;
  final int? Function()? _verifiedConnection;
  final SyncRun Function()? _startRun;

  final int maxBatchesPerPass;
  final int maxPagesPerPass;
  final int pageSize;

  final ValueNotifier<HistorySyncStatus> _status;

  ValueListenable<HistorySyncStatus> get status => _status;

  void _update({
    Object? lastError = _keep,
    String? syncRefusal,
    bool? waitingForServerSupport,
    List<HistoryServerEvent>? blockedConflicts,
    bool? serverRegressed,
  }) {
    final s = _status.value;
    _status.value = HistorySyncStatus(
      lastError: identical(lastError, _keep)
          ? s.lastError
          : lastError as String?,
      // Every call that sets lastError sets the refusal too (null unless
      // given); a call that leaves lastError alone leaves it alone.
      syncRefusal: identical(lastError, _keep) ? s.syncRefusal : syncRefusal,
      waitingForServerSupport:
          waitingForServerSupport ?? s.waitingForServerSupport,
      blockedConflicts: blockedConflicts ?? s.blockedConflicts,
      serverRegressed: serverRegressed ?? s.serverRegressed,
    );
  }

  static const _keep = Object();

  /// This pass quarantined events (a 409 or 413/422): not a clean pass.
  bool _quarantinedThisPass = false;

  /// This pass, for the time of its good end and the listens it sends.
  SyncRun? _run;

  /// The event cap for upload batches. A 413 (or a 422 that names no event)
  /// on a batch of several events halves it, and the smaller size is kept
  /// for later passes: whatever refused the body (a proxy's size limit)
  /// usually still does. Only an event refused on its own is quarantined.
  int _batchEvents = HistoryRepository.maxBatchEvents;

  Future<PassOutcome> runPass(Set<String> reasons) async {
    if (_isOffline()) return const PassFailed(BackoffReason.offline);
    final token = _verifiedToken();
    if (token == null) return const PassFailed(BackoffReason.offline);
    final connection = _verifiedConnection?.call();
    // A server found without support is rechecked through its capabilities
    // (/app/info), never by calling the history endpoints again; a cached
    // "supported" may predate the 404 that set this.
    if (_status.value.waitingForServerSupport) {
      try {
        await _refreshCapabilities?.call();
      } catch (_) {
        // the capability read below decides
      }
    }
    final supported = await _supportsHistory();
    if (!_canRequest(token)) return const PassFailed(BackoffReason.offline);
    if (supported == null) {
      _update(waitingForServerSupport: false);
      return const PassFailed(BackoffReason.transient);
    }
    if (!supported) return _capabilityMissing();
    if (_status.value.waitingForServerSupport) {
      _update(waitingForServerSupport: false);
    }

    _quarantinedThisPass = false;
    _run = _startRun?.call();
    try {
      final upload = await _upload(token, connection);
      if (upload is PassParked) return upload;
      if (upload is PassFailed &&
          upload.reason == BackoffReason.capabilityMissing) {
        return upload;
      }
      // Another server answered: nothing further is sent this pass.
      if (upload is PassFailed && upload.reason == BackoffReason.offline) {
        return upload;
      }
      final pull = await _pull(token, connection);
      if (pull is PassParked) return pull;
      if (pull is PassFailed) return pull;
      if (upload is PassFailed) return upload;
      return await _finish(upload, pull);
    } on BindingFencedException {
      // A reset fenced this session's store: nothing left to sync.
      return const PassDone();
    } catch (error) {
      // Anything else (a local database error, a bug) is visible in the
      // diagnostics instead of only in the runner's log.
      _update(lastError: '$error');
      return const PassFailed(BackoffReason.transient);
    }
  }

  /// The end of a pass whose [upload] and [pull] did not fail.
  Future<PassOutcome> _finish(PassOutcome upload, PassOutcome pull) async {
    final hasMore = upload is PassMoreWork || pull is PassMoreWork;
    if (_status.value.blockedConflicts.isNotEmpty ||
        _status.value.serverRegressed) {
      // A blocked pull is a diagnostic, not a long wait; uploads that
      // still have work go on.
      return hasMore ? const PassMoreWork() : const PassDone();
    }
    // Clean: clear the last error, unless this pass quarantined events
    // (they stay visible in diagnostics until resolved).
    if (!_quarantinedThisPass) _update(lastError: null);
    if (hasMore) return const PassMoreWork();
    if (!_quarantinedThisPass) await _run?.endedWell();
    return const PassDone();
  }

  PassFailed _capabilityMissing() {
    _update(waitingForServerSupport: true);
    return const PassFailed(BackoffReason.capabilityMissing);
  }

  bool _canRequest(String token) => !_isOffline() && _verifiedToken() == token;

  /// Up to [maxBatchesPerPass] batches. [PassDone] when nothing is left,
  /// [PassMoreWork] when the budget ran out, [PassFailed] when uploading
  /// stopped (the pull still runs, except for a missing endpoint).
  Future<PassOutcome> _upload(String token, int? connection) async {
    for (var i = 0; i < maxBatchesPerPass; i++) {
      final batch = await _repository.nextUploadBatch(
        token,
        maxEvents: _batchEvents,
      );
      if (batch == null) return const PassDone();
      if (!_canRequest(token)) return const PassFailed(BackoffReason.offline);
      try {
        final ack = await _send(token, batch);
        if (ack is List && ack.length < batch.events.length) {
          // Unacknowledged events stay pending; don't resend them in a loop.
          _update(
            lastError:
                'The server acknowledged ${ack.length} of '
                '${batch.events.length} history events',
          );
          return const PassFailed(BackoffReason.transient);
        }
      } on ApiException catch (e) {
        if (e.statusCode == 401) return const PassParked();
        _update(
          lastError: e.detailMessage ?? e.toString(),
          syncRefusal: e.finalRefusalMessage,
        );
        switch (e.statusCode) {
          case 409:
            final conflicting = e.details?['conflicting_event_uuids'];
            final ids = conflicting is List
                ? batch.eventUuids.where(conflicting.contains).toList()
                : <String>[];
            if (ids.isEmpty) {
              _update(
                lastError:
                    'Invalid history conflict response: no submitted UUIDs',
              );
              return const PassFailed(BackoffReason.transient);
            }
            await _quarantine(
              token,
              ids,
              HistoryFailureReason.conflict,
              e.detailMessage,
            );
          case 413 when batch.events.length > 1:
            _batchEvents = batch.events.length ~/ 2;
          case 413:
            await _quarantine(
              token,
              batch.eventUuids,
              HistoryFailureReason.rejected,
              e.detailMessage,
            );
          case 422:
            final indices = <int>{};
            for (final error in e.validationErrors ?? const []) {
              final loc = error is Map ? error['loc'] : null;
              if (loc is List && loc.length >= 3) {
                final index = loc[2];
                if (loc[0] == 'body' &&
                    loc[1] == 'events' &&
                    index is int &&
                    index >= 0 &&
                    index < batch.events.length) {
                  indices.add(index);
                }
              }
            }
            if (indices.isEmpty && batch.events.length > 1) {
              _batchEvents = batch.events.length ~/ 2;
              continue;
            }
            final ids = indices.isEmpty
                ? batch.eventUuids
                : [for (final index in indices) batch.events[index].eventUuid];
            await _quarantine(
              token,
              ids,
              HistoryFailureReason.rejected,
              e.detailMessage,
            );
          case 404:
            return _capabilityMissing();
          default:
            return PassFailed(
              BackoffReason.transient,
              retryAfter: e.retryAfter,
            );
        }
      } on ServerInstanceChangedException catch (e) {
        // Thrown before applyAck: nothing was written. No lastError (ids must
        // not appear); wait for the next verified connection.
        _onServerInstanceChanged?.call(e, connection);
        return const PassFailed(BackoffReason.offline);
      } on TokenWithheldException {
        // The connection dropped between the check and the send: a quiet
        // wait for the next verified connection, no error for the person.
        return const PassFailed(BackoffReason.offline);
      } on HistoryProtocolException catch (e) {
        _update(lastError: e.message);
        return const PassFailed(BackoffReason.transient);
      } on NetworkException catch (e) {
        _update(lastError: e.toString());
        return const PassFailed(BackoffReason.transient);
      }
    }
    return const PassMoreWork();
  }

  /// Sends [batch], applies the server's acknowledgement, which it returns,
  /// and counts the listens in it.
  Future<Object?> _send(String token, HistoryUploadBatch batch) async {
    final ack = await _api.post(batch);
    await _repository.applyAck(token, batch.eventUuids, ack);
    final taken = ack is List ? ack.toSet() : const <Object?>{};
    final listens = batch.events.where(
      (e) => e.kind == HistoryKind.play && taken.contains(e.eventUuid),
    );
    if (listens.isNotEmpty) await _run?.listensSent(listens.length);
    return ack;
  }

  Future<void> _quarantine(
    String token,
    List<String> uuids,
    String reason,
    String? detail,
  ) async {
    _quarantinedThisPass = true;
    for (final uuid in uuids) {
      await _repository.recordFailure(
        token,
        uuid,
        reason: reason,
        detail: detail,
      );
    }
  }

  /// Asks the server for its events outside a pass, so that a restore is known
  /// now. Whether the server answered.
  Future<bool> pullNow() async {
    final token = _verifiedToken();
    if (token == null) return false;
    return switch (await _pull(token, _verifiedConnection?.call())) {
      PassDone() || PassMoreWork() => true,
      PassFailed() || PassParked() => false,
    };
  }

  /// Up to [maxPagesPerPass] pages from the `history` cursor.
  Future<PassOutcome> _pull(String token, int? connection) async {
    try {
      var hasMore = false;
      for (var i = 0; i < maxPagesPerPass; i++) {
        final (value: after, :startMark) = await _cursors.place(
          SyncStream.history,
        );
        if (!_canRequest(token)) return const PassFailed(BackoffReason.offline);
        final page = await _api.changes(
          after: after,
          startMark: startMark,
          limit: pageSize,
        );
        hasMore |= await _repository.applyPage(
          token,
          requestedAfter: after,
          page: page,
        );
        if (page.nextCursor == null) return _pulled(hasMore: hasMore);
      }
      return const PassMoreWork();
    } on ServerInstanceChangedException catch (e) {
      // Another server answered; the page was not committed.
      // Report it and wait for the next verified connection (no lastError:
      // its text must not carry instance ids).
      _onServerInstanceChanged?.call(e, connection);
      return const PassFailed(BackoffReason.offline);
    } on TokenWithheldException {
      // As in the upload: a quiet wait, no lastError.
      return const PassFailed(BackoffReason.offline);
    } on HistoryPayloadConflict catch (e) {
      _update(lastError: e.toString(), blockedConflicts: e.events);
      return const PassDone();
    } on ServerRegressedException catch (e) {
      return _afterRestore(token, e);
    } on FormatException catch (e) {
      _update(lastError: e.message);
      return const PassFailed(BackoffReason.transient);
    } on HistoryProtocolException catch (e) {
      _update(lastError: e.message);
      return const PassFailed(BackoffReason.transient);
    } on ApiException catch (e) {
      if (e.statusCode == 401) return const PassParked();
      _update(
        lastError: e.detailMessage ?? e.toString(),
        syncRefusal: e.finalRefusalMessage,
      );
      // A missing endpoint is a server without history support, like a
      // missing upload endpoint: wait for the capability, don't retry.
      if (e.statusCode == 404) return _capabilityMissing();
      return PassFailed(BackoffReason.transient, retryAfter: e.retryAfter);
    } on NetworkException catch (e) {
      _update(lastError: e.toString());
      return const PassFailed(BackoffReason.transient);
    }
  }

  /// The end of a pull that read the last page.
  PassOutcome _pulled({required bool hasMore}) {
    _update(blockedConflicts: const [], serverRegressed: false);
    return hasMore ? const PassMoreWork() : const PassDone();
  }

  /// The end of a pull that found the server restored: the next pass sends it
  /// the listens again. They wait before the status tells of the restore.
  Future<PassOutcome> _afterRestore(
    String token,
    ServerRegressedException restore,
  ) async {
    final hasEvents = await _repository.sendAllAgain(token);
    _update(lastError: restore.toString(), serverRegressed: true);
    return hasEvents ? const PassMoreWork() : const PassDone();
  }
}
