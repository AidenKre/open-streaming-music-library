import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/pending_edit_display.dart' show editTrackName;
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:riverpod/riverpod.dart';

/// One blocked conflict: this device's payload and the server's (the
/// "Keep the server's version" action shows both).
typedef HistoryConflictPair = ({
  HistoryEventPayload local,
  HistoryServerEvent server,
});

/// What the history diagnostics row and page show. Model state.
@immutable
class HistoryDiagnostics {
  const HistoryDiagnostics({
    this.pending = 0,
    this.pendingListens = 0,
    this.quarantined = 0,
    this.lastError,
    this.syncRefusal,
    this.waitingForServerSupport = false,
    this.serverRegressed = false,
    this.conflicts = const [],
    this.frozenListens = 0,
    this.listenError,
    this.trackNames = const {},
  });

  /// Unsent events still eligible for upload.
  final int pending;

  /// The listens among all unsent events, whatever their date.
  final int pendingListens;

  /// Unsent events held back by a failure record (conflict, rejected,
  /// oversized).
  final int quarantined;
  final String? lastError;

  /// The server's sentence when the last sync failure was a final refusal.
  final String? syncRefusal;
  final bool waitingForServerSupport;
  final bool serverRegressed;
  final List<HistoryConflictPair> conflicts;

  /// Listens whose finalization failed, kept with their final payload and
  /// retried.
  final int frozenListens;

  /// The last listen recording failure, null once a listen is saved after it.
  final String? listenError;

  /// The name a person reads for each conflict's track, by the event's
  /// track reference. A reference missing here is
  /// shown as `unknownTrackName`, never as the reference itself.
  final Map<String, String> trackNames;

  /// The state in one line. Of several that hold, the most serious one. While
  /// [isOffline], a failed sync is no news as long as something waits.
  String summary({required bool isOffline}) {
    if (serverRegressed) return 'Server history looks restored';
    if (conflicts.isNotEmpty) {
      return countText(
        conflicts.length,
        '1 conflict needs your choice',
        'conflicts need your choice',
      );
    }
    if (waitingForServerSupport) return 'Waiting for server history support';
    if (quarantined > 0) {
      return countText(quarantined, '1 event held back', 'events held back');
    }
    if (lastError != null && !(isOffline && pending > 0)) {
      return 'Last sync failed';
    }
    if (frozenListens > 0) {
      return countText(
        frozenListens,
        '1 listen waiting to be saved',
        'listens waiting to be saved',
      );
    }
    if (pending > 0) {
      return countText(
        pending,
        '1 event waiting to upload',
        'events waiting to upload',
      );
    }
    if (listenError != null) return 'A listen could not be saved';
    return 'Up to date';
  }
}

/// The live history diagnostics: the store's counts plus the sync status,
/// with each blocked conflict paired with this device's payload. Emits
/// whenever either changes.
final historyDiagnosticsProvider = StreamProvider<HistoryDiagnostics>((ref) {
  final repository = ref.read(historyRepositoryProvider);
  final status = ref.read(historySyncServiceProvider).status;
  final listenError = ref.read(listenRecordingErrorProvider);
  var frozenListens = 0;
  int? pendingListens;
  final controller = StreamController<HistoryDiagnostics>();
  HistorySyncCounts? counts;
  var closed = false;
  var publishSequence = 0;

  Future<void> publish() async {
    final sequence = ++publishSequence;
    final c = counts;
    final waiting = pendingListens;
    if (c == null || waiting == null) return;
    final s = status.value;
    final conflicts = <HistoryConflictPair>[];
    for (final server in s.blockedConflicts) {
      final local = await repository.localPayload(server.payload.eventUuid);
      // The same on both sides: the server's version was kept, and no pull has
      // ended since.
      if (local == null || local == server.payload) continue;
      conflicts.add((local: local, server: server));
    }
    // Each conflict's track as a person knows it, never its reference.
    final trackNames = <String, String>{};
    for (final pair in conflicts) {
      for (final reference in {
        pair.local.entityRef,
        pair.server.payload.entityRef,
      }) {
        if (trackNames.containsKey(reference)) continue;
        try {
          trackNames[reference] = editTrackName(
            track: await ref.read(browseRepositoryProvider).getTrack(reference),
          );
        } catch (_) {
          // Unknown: the card shows Unknown track.
        }
      }
    }
    if (closed || sequence != publishSequence) return;
    controller.add(
      HistoryDiagnostics(
        pending: c.pending,
        pendingListens: waiting,
        quarantined: c.quarantined,
        lastError: s.lastError,
        syncRefusal: s.syncRefusal,
        waitingForServerSupport: s.waitingForServerSupport,
        serverRegressed: s.serverRegressed,
        conflicts: conflicts,
        frozenListens: frozenListens,
        listenError: listenError.value,
        trackNames: trackNames,
      ),
    );
  }

  void onStatus() => unawaited(publish());
  status.addListener(onStatus);
  listenError.addListener(onStatus);
  final frozenSub = repository.watchFrozenListenCount().listen((n) {
    frozenListens = n;
    unawaited(publish());
  }, onError: controller.addError);
  final listensSub = repository.watchPendingListenCount().listen((n) {
    pendingListens = n;
    unawaited(publish());
  }, onError: controller.addError);
  final countsSub = repository.watchCounts().listen((c) {
    counts = c;
    unawaited(publish());
  }, onError: controller.addError);
  ref.onDispose(() {
    closed = true;
    status.removeListener(onStatus);
    listenError.removeListener(onStatus);
    unawaited(frozenSub.cancel());
    unawaited(listensSub.cancel());
    unawaited(countsSub.cancel());
    unawaited(controller.close());
  });
  return controller.stream;
});

/// The history diagnostics actions (the rules).
class HistoryDiagnosticsActions {
  HistoryDiagnosticsActions(this._ref);

  final Ref _ref;

  /// The current binding token, captured when a user action starts (like
  /// the edit outbox's user writes); null without a binding row (no
  /// session, or a reset started), and then the action does nothing. The
  /// requested pass itself still waits for a verified connection.
  Future<String?> _token() async =>
      (await _ref.read(serverBindingRepositoryProvider).current())
          ?.localBindingId;

  /// Retry now: clears the rejected/oversized quarantine (conflicts stay —
  /// only "Keep the server's version" resolves them) and requests a pass that
  /// bypasses the backoff.
  Future<void> retry() async {
    final token = await _token();
    if (token == null) return;
    await _ref.read(historyRepositoryProvider).clearRetryableFailures(token);
    _ref.read(historyRunnerProvider).request('retry', bypassBackoff: true);
  }

  /// Resolve one conflict with the server's payload, then sync on.
  Future<void> keepServerVersion(HistoryServerEvent server) async {
    final token = await _token();
    if (token == null) return;
    await _ref.read(historyRepositoryProvider).keepServerVersion(token, server);
    _ref
        .read(historyRunnerProvider)
        .request('keepServerVersion', bypassBackoff: true);
  }
}

final historyDiagnosticsActionsProvider = Provider<HistoryDiagnosticsActions>(
  HistoryDiagnosticsActions.new,
);
