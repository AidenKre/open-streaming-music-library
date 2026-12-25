// The live Uploads page state: the current binding's
// intents, the running transfers' progress, the offline flag, the session's
// server block and the uploads feature block, combined into one
// [UploadsOverview]. Model code: nothing from ui/.
import 'dart:async';

import 'package:frontend/api/uploads_api.dart' show uploadsApiProvider;
import 'package:frontend/models/dto/upload_dtos.dart'
    show UploadBatch, UploadUsage;
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart'
    show serverBindingRepositoryProvider;
import 'package:frontend/repositories/server_binding_repository.dart'
    show ServerBindingRepository;
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/live_value.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/dismissed_uploads.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show UploadIntentRecord, UploadIntentStore;
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:riverpod/riverpod.dart';

/// Bytes sent per running transfer (the upload manager's progress), live.
final uploadProgressProvider = Provider<Map<String, int>>(
  (ref) => liveValue(ref, ref.watch(uploadManagerProvider).progress),
);

/// The batches another device is sending (the upload manager's), live.
final uploadOtherDeviceSendingProvider = Provider<Set<String>>(
  (ref) => liveValue(ref, ref.watch(uploadManagerProvider).otherDeviceSending),
);

/// The runs whose files wait for the server to answer (the upload
/// manager's), live.
final uploadRunsWaitingForServerProvider = Provider<Set<String>>(
  (ref) => liveValue(
    ref,
    ref.watch(uploadManagerProvider).preparationsWaitingForServer,
  ),
);

/// The current binding's intent counts per run and state, live: one grouped
/// query; empty without a binding.
final uploadRunCountsProvider =
    StreamProvider<Map<String, Map<UploadItemState, int>>>((ref) {
      final store = ref.read(uploadIntentStoreProvider);
      final binding = ref.read(serverBindingRepositoryProvider);
      return () async* {
        final token = (await binding.current())?.localBindingId;
        if (token == null) {
          yield const <String, Map<UploadItemState, int>>{};
          return;
        }
        yield* store.watchRunCounts(token);
      }();
    });

/// The current binding's counts of the list's rows by group (a ZIP's files
/// are counted under their archive, a dismissed upload not at all): one
/// grouped query; null without a binding, where nothing is known.
final uploadStateCountsProvider = StreamProvider<Map<UploadGroup, int>?>((ref) {
  final store = ref.read(uploadIntentStoreProvider);
  final binding = ref.read(serverBindingRepositoryProvider);
  return () async* {
    final token = (await binding.current())?.localBindingId;
    if (token == null) {
      yield null;
      return;
    }
    yield* store.watchTopLevelCounts(token);
  }();
});

/// How many rows the Uploads list reads at once; the list keeps only the
/// pages it has shown.
const uploadsListPageSize = 100;

/// What the Uploads list reads for the current binding: how many rows it has
/// and one page of them. A binding that is gone
/// gives no rows.
class UploadsListReads {
  UploadsListReads(this._store, this._binding);
  final UploadIntentStore _store;
  final ServerBindingRepository _binding;

  /// The number of listed rows under [filter], live: the sum of their
  /// grouped counts (every listed row is in exactly one group), emitted
  /// again only when the number differs.
  Stream<int> watchRowCount({UploadFilter filter = UploadFilter.all}) async* {
    final token = (await _binding.current())?.localBindingId;
    if (token == null) {
      yield 0;
      return;
    }
    yield* _store
        .watchTopLevelCounts(token)
        .map((groups) => UploadIntentStore.countUnder(groups, filter))
        .distinct();
  }

  /// [limit] rows of those under [filter] from [offset], in the list's order,
  /// live.
  Stream<List<UploadIntentRecord>> watchPage({
    required int offset,
    required int limit,
    UploadFilter filter = UploadFilter.all,
  }) async* {
    final token = (await _binding.current())?.localBindingId;
    if (token == null) {
      yield const <UploadIntentRecord>[];
      return;
    }
    yield* _store.watchPage(
      token,
      offset: offset,
      limit: limit,
      filter: filter,
    );
  }
}

final uploadsListReadsProvider = Provider<UploadsListReads>(
  (ref) => UploadsListReads(
    ref.read(uploadIntentStoreProvider),
    ref.read(serverBindingRepositoryProvider),
  ),
);

/// Finds an upload of the current binding as it is stored now; null when it is
/// gone.
final findUploadProvider =
    Provider<Future<UploadIntentRecord?> Function(String itemUuid)>((ref) {
      final store = ref.read(uploadIntentStoreProvider);
      final binding = ref.read(serverBindingRepositoryProvider);
      return (itemUuid) async {
        final token = (await binding.current())?.localBindingId;
        return token == null ? null : store.find(token, itemUuid);
      };
    });

/// The current binding's run rows, live: it changes whenever a run row
/// changes, whatever its counts of intents do (a run whose every file was
/// skipped has no intent); empty without a binding.
final uploadRunsProvider = StreamProvider<List<UploadRun>>((ref) {
  final runs = ref.read(uploadRunStoreProvider);
  final binding = ref.read(serverBindingRepositoryProvider);
  return () async* {
    final token = (await binding.current())?.localBindingId;
    if (token == null) {
      yield const <UploadRun>[];
      return;
    }
    yield* runs.watchForBinding(token);
  }();
});

/// The server's latest summary per batch (the upload manager's polling), live.
final uploadBatchesProvider = Provider<Map<String, UploadBatch>>(
  (ref) => liveValue(ref, ref.watch(uploadManagerProvider).batches),
);

/// What the tally lines read besides the batches: the run each batch belongs
/// to; per run with a `failed` row, the rows the app cancelled itself; and,
/// when a run has a `duplicate` row, those never sent. Read again whenever the
/// run counts or the batches change. With no batch and no such row nothing is
/// read at all.
final uploadTallyReadsProvider = FutureProvider<UploadTallyReads>((ref) async {
  final runCounts = ref.watch(uploadRunCountsProvider).value ?? const {};
  final batches = ref.watch(uploadBatchesProvider);
  final failedRuns = [
    for (final e in runCounts.entries)
      if ((e.value[UploadItemState.failed] ?? 0) > 0) e.key,
  ];
  final skipped = runCounts.values.any(
    (byState) => (byState[UploadItemState.duplicate] ?? 0) > 0,
  );
  const none = UploadTallyReads(
    batchRuns: {},
    selfCancelled: {},
    batchesRead: {},
  );
  if (batches.isEmpty && failedRuns.isEmpty && !skipped) return none;
  final token = (await ref.read(serverBindingRepositoryProvider).current())
      ?.localBindingId;
  if (token == null) return none;
  final store = ref.read(uploadIntentStoreProvider);
  final batchesRead = batches.keys.toSet();
  return UploadTallyReads(
    batchesRead: batchesRead,
    batchRuns: await store.batchRuns(token, batchesRead),
    unsentBatchRuns: await store.unsentBatchRuns(token),
    selfCancelled: {
      for (final run in failedRuns)
        run: await store.selfCancelledCounts(token, run),
    },
    skippedUnsent: skipped ? await store.skippedUnsentCounts(token) : const {},
  );
});

/// What the Uploads page shows; null until the counts have loaded. It reads
/// no intent row: the totals are the grouped counts of the list's rows. A run
/// the person dismissed is not in it.
final uploadsOverviewProvider = Provider<UploadsOverview?>((ref) {
  // Listened (not watched) so the block starts loading with the intents
  // without rebuilding this provider while they are still on their way.
  ref.listen(uploadsFeatureProvider, (_, _) {});
  final stateCounts = ref.watch(uploadStateCountsProvider);
  final runCounts = ref.watch(uploadRunCountsProvider).value;
  if (!stateCounts.hasValue || runCounts == null) return null;
  final featureAsync = ref.watch(uploadsFeatureProvider);
  // An error counts as no block, except FeatureInfoUnknown: nothing is known
  // about the server yet, so the page waits for it rather than saying the
  // server doesn't offer uploads.
  final feature = featureAsync.value;
  return UploadsOverview.of(
    topLevelCounts: stateCounts.value ?? const {},
    runCounts: runCounts,
    runs: watchNotDismissed(
      ref,
      ref.watch(uploadRunsProvider).value ?? const [],
      runCounts,
    ),
    batches: ref.watch(uploadBatchesProvider),
    tallyReads: ref.watch(uploadTallyReadsProvider).value,
    otherDeviceSending: ref.watch(uploadOtherDeviceSendingProvider),
    runsWaitingForServer: ref.watch(uploadRunsWaitingForServerProvider),
    availability: uploadsAvailability(
      offline: ref.watch(offlineModeProvider),
      blocked: ref.watch(serverBlockedProvider),
      feature: feature,
      // Loading only before the first answer: a refresh keeps the value.
      featureLoading:
          (!featureAsync.hasValue && !featureAsync.hasError) ||
          featureAsync.error is FeatureInfoUnknown,
    ),
    transfersPaused: ref.watch(streamsUnavailableNowProvider),
  );
});

/// How often the usage figures are read again while an item is in progress.
const usageRefreshInterval = Duration(seconds: 30);

/// The caller's storage use (`GET /tracks/uploads/usage`), kept fresh: read
/// on [refresh] (the Uploads page asks when it opens), when a batch ends,
/// and every [usageRefreshInterval] while an item of this device is in
/// progress. Null until the first read; a read that cannot be made (offline,
/// the server not verified, an error) leaves the last figures.
class UploadUsageNotifier extends Notifier<UploadUsage?> {
  Timer? _timer;
  bool _reading = false;
  bool _readAgain = false;

  @override
  UploadUsage? build() {
    ref.onDispose(() {
      _timer?.cancel();
      _timer = null;
    });

    ref.listen(uploadStateCountsProvider, (_, next) {
      final counts = next.value;
      final running =
          counts != null &&
          counts.entries.any((e) => e.value > 0 && _movesHere(e.key));
      if (!running) {
        // Local work that was in progress just ended: read the figures once,
        // whatever the batch list saw.
        if (_timer != null) unawaited(refresh());
        _timer?.cancel();
        _timer = null;
      } else {
        _timer ??= Timer.periodic(usageRefreshInterval, (_) => refresh());
      }
    }, fireImmediately: true);

    // A batch that was in progress and now holds no item in progress ended.
    final batches = ref.read(uploadManagerProvider).batches;
    var before = batches.value;
    void onBatches() {
      final now = batches.value;
      final ended = now.values.any((b) {
        final old = before[b.batchUuid];
        return old != null && _inProgress(old) && !_inProgress(b);
      });
      before = now;
      if (ended) unawaited(refresh());
    }

    batches.addListener(onBatches);
    ref.onDispose(() => batches.removeListener(onBatches));
    return null;
  }

  /// Whether the rows of [group] are in progress; those waiting for their
  /// folder are not.
  static bool _movesHere(UploadGroup group) => switch (group) {
    SameStateUploads(:final state) => UploadStateGroup.inProgress.contains(
      state,
    ),
    RefusedReviewUploads() ||
    WaitingForFolderUploads() ||
    OtherDeviceUploads() => false,
  };

  static bool _inProgress(UploadBatch batch) => batch.stateCounts.entries.any(
    (e) => e.value > 0 && UploadStateGroup.inProgress.contains(.of(e.key)),
  );

  /// Reads the route now. A read in flight is followed by one more read, so
  /// the figures never lag behind the request. A read that throws leaves
  /// the last figures.
  Future<void> refresh() async {
    if (_reading) {
      _readAgain = true;
      return;
    }
    _reading = true;
    try {
      do {
        _readAgain = false;
        try {
          final usage = await ref.read(uploadsApiProvider).usage();
          if (!ref.mounted) return;
          state = usage;
        } catch (_) {
          // Not connected or the server said no: the last figures stay.
        }
      } while (_readAgain && ref.mounted);
    } finally {
      _reading = false;
    }
  }
}

final uploadUsageProvider = NotifierProvider<UploadUsageNotifier, UploadUsage?>(
  UploadUsageNotifier.new,
);
